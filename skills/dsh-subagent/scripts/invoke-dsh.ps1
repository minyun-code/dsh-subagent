[CmdletBinding()]
param(
    [string]$Prompt,
    [string]$PromptFile,
    [switch]$Stdin,
    [string]$WorkDir = (Get-Location).Path,
    [ValidateSet('read-only', 'workspace-write')]
    [string]$Mode = 'read-only',
    [string]$Provider,
    [string]$Model,
    [string]$SessionId,
    [switch]$Json,
    [string[]]$AddDir,
    [string]$PatchFile,
    [switch]$NoDesktopSync,
    [string]$Proxy,
    [string]$DshRoot,
    [string]$DshBin,
    [int]$TimeoutSec = 600,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom

function Quote-WinArg([string]$Arg) {
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    $sb = [System.Text.StringBuilder]::new('"')
    $bs = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq '\') {
            $bs++
        } elseif ($ch -eq '"') {
            [void]$sb.Append('\', $bs * 2 + 1)
            [void]$sb.Append('"')
            $bs = 0
        } else {
            if ($bs -gt 0) { [void]$sb.Append('\', $bs); $bs = 0 }
            [void]$sb.Append($ch)
        }
    }
    if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Stop-ProcessTree([System.Diagnostics.Process]$Process) {
    if ($null -eq $Process) { return }
    try {
        $Process.Kill($true)
        return
    } catch {}
    try {
        if (-not $Process.HasExited) {
            & taskkill.exe /PID $Process.Id /T /F 2>$null | Out-Null
        }
    } catch {}
    try {
        if (-not $Process.HasExited) { $Process.Kill() }
    } catch {}
}

function Get-LocalConfig {
    $result = @{}
    $candidates = [System.Collections.Generic.List[string]]::new()

    $userCfgDir = Join-Path (Join-Path $HOME '.config') 'dsh-subagent'
    $candidates.Add((Join-Path $userCfgDir 'config.json'))

    $skillDir = Split-Path -Parent $PSScriptRoot
    $skillsParent = Split-Path -Parent $skillDir
    if ($skillsParent -and (Split-Path -Leaf $skillsParent) -eq 'skills') {
        $pluginRoot = Split-Path -Parent $skillsParent
        if ($pluginRoot) {
            $candidates.Add((Join-Path $pluginRoot 'local.config.json'))
        }
    }
    $candidates.Add((Join-Path $skillDir 'local.config.json'))

    foreach ($cfgPath in $candidates) {
        if (-not (Test-Path -LiteralPath $cfgPath)) { continue }
        try {
            $raw = [System.IO.File]::ReadAllText($cfgPath, $utf8NoBom)
            $obj = $raw | ConvertFrom-Json
            if ($null -eq $obj) { continue }
            foreach ($prop in $obj.PSObject.Properties) {
                if ($null -ne $prop.Value -and -not [string]::IsNullOrWhiteSpace([string]$prop.Value)) {
                    $result[$prop.Name] = [string]$prop.Value
                }
            }
        } catch {
            [Console]::Error.WriteLine("[dsh-subagent] Warning: failed to parse config ${cfgPath}: $($_.Exception.Message)")
        }
    }
    return $result
}

function Resolve-DshFromRoot([string]$RootDir) {
    if ([string]::IsNullOrWhiteSpace($RootDir) -or -not (Test-Path -LiteralPath $RootDir)) {
        return $null
    }
    $resolvedRoot = (Resolve-Path -LiteralPath $RootDir).Path
    $electronExe = Join-Path $resolvedRoot 'DeepSeek Harness.exe'
    $appAsar = Join-Path (Join-Path $resolvedRoot 'resources') 'app.asar'
    $cliJs = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $appAsar 'dsh') 'node_modules') '@deepseek-ai') 'dsh-desktop-host') 'lib') 'cli.js'
    $cmdFallback = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $resolvedRoot 'resources') 'runtime') 'cli') 'bin') 'dsh.cmd'

    if ((Test-Path -LiteralPath $electronExe) -and (Test-Path -LiteralPath $appAsar)) {
        return @{
            Kind        = 'electron'
            Root        = $resolvedRoot
            ElectronExe = $electronExe
            CliJs       = $cliJs
            FallbackCmd = if (Test-Path -LiteralPath $cmdFallback) { $cmdFallback } else { $null }
            DisplayPath = $electronExe
        }
    }
    if (Test-Path -LiteralPath $cmdFallback) {
        return @{
            Kind        = 'cmd'
            Root        = $resolvedRoot
            ElectronExe = $null
            CliJs       = $null
            FallbackCmd = $cmdFallback
            DisplayPath = $cmdFallback
        }
    }
    return $null
}

function Resolve-DshCandidate([string]$CandidatePath) {
    if ([string]::IsNullOrWhiteSpace($CandidatePath)) { return $null }
    if (-not (Test-Path -LiteralPath $CandidatePath)) { return $null }

    $resolved = (Resolve-Path -LiteralPath $CandidatePath).Path
    $selfCmd = Join-Path $PSScriptRoot 'invoke-dsh.cmd'
    if ([string]::Equals($resolved, $selfCmd, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $null
    }

    if (Test-Path -LiteralPath $resolved -PathType Container) {
        return Resolve-DshFromRoot -RootDir $resolved
    }

    $ext = [System.IO.Path]::GetExtension($resolved).ToLowerInvariant()
    $leaf = [System.IO.Path]::GetFileName($resolved)
    if ($leaf -ieq 'DeepSeek Harness.exe') {
        return Resolve-DshFromRoot -RootDir (Split-Path -Parent $resolved)
    }

    # Walk up ancestors from dsh.cmd to prefer direct Electron runtime (isolated bundled Node 24)
    $cur = Split-Path -Parent $resolved
    for ($i = 0; $i -lt 6 -and $cur; $i++) {
        $fromRoot = Resolve-DshFromRoot -RootDir $cur
        if ($fromRoot -and $fromRoot.Kind -eq 'electron') {
            return $fromRoot
        }
        $parent = Split-Path -Parent $cur
        if (-not $parent -or $parent -eq $cur) { break }
        $cur = $parent
    }

    if ($ext -eq '.cmd' -or $ext -eq '.bat') {
        return @{
            Kind        = 'cmd'
            Root        = (Split-Path -Parent $resolved)
            ElectronExe = $null
            CliJs       = $null
            FallbackCmd = $resolved
            DisplayPath = $resolved
        }
    }

    return $null
}

function Find-DshViaRegistry {
    $regPaths = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($rp in $regPaths) {
        try {
            $entries = Get-ItemProperty -Path $rp -ErrorAction SilentlyContinue | Where-Object {
                $_.DisplayName -and ($_.DisplayName -like '*DeepSeek Harness*')
            }
            foreach ($entry in $entries) {
                if ($entry.InstallLocation) {
                    $loc = ([string]$entry.InstallLocation).Trim().Trim('"')
                    $hit = Resolve-DshFromRoot -RootDir $loc
                    if ($hit) { return $hit }
                }
                if ($entry.DisplayIcon) {
                    $icon = ([string]$entry.DisplayIcon).Trim().Trim('"')
                    $icon = ($icon -split ',')[0].Trim().Trim('"')
                    if ($icon -and (Test-Path -LiteralPath $icon)) {
                        $hit = Resolve-DshFromRoot -RootDir (Split-Path -Parent $icon)
                        if ($hit) { return $hit }
                    }
                }
            }
        } catch {}
    }
    return $null
}

function Resolve-DshRuntime {
    param(
        [string]$ExplicitRoot,
        [string]$ExplicitBin,
        [hashtable]$LocalConfig
    )

    # Tier 1: Explicit parameters
    if (-not [string]::IsNullOrWhiteSpace($ExplicitRoot)) {
        $hit = Resolve-DshCandidate -CandidatePath $ExplicitRoot
        if ($hit) {
            $hit['Source'] = 'param:DshRoot'
            return $hit
        }
        [Console]::Error.WriteLine("[dsh-subagent] Specified -DshRoot is invalid or missing DeepSeek Harness runtime: $ExplicitRoot")
        exit 127
    }
    if (-not [string]::IsNullOrWhiteSpace($ExplicitBin)) {
        $hit = Resolve-DshCandidate -CandidatePath $ExplicitBin
        if ($hit) {
            $hit['Source'] = 'param:DshBin'
            return $hit
        }
        [Console]::Error.WriteLine("[dsh-subagent] Specified -DshBin not found or invalid: $ExplicitBin")
        exit 127
    }

    # Tier 2: Environment variables
    foreach ($envName in @('DSH_SUBAGENT_ROOT', 'DSH_APP_DIR', 'DSH_SUBAGENT_BIN', 'DSH_BIN')) {
        $envVal = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($envVal)) {
            $hit = Resolve-DshCandidate -CandidatePath $envVal
            if ($hit) {
                $hit['Source'] = "env:$envName"
                return $hit
            }
        }
    }

    # Tier 3: Local config (written during install or by user)
    if ($LocalConfig) {
        foreach ($cfgKey in @('dshRoot', 'dshBin')) {
            if ($LocalConfig.ContainsKey($cfgKey)) {
                $hit = Resolve-DshCandidate -CandidatePath $LocalConfig[$cfgKey]
                if ($hit) {
                    $hit['Source'] = "local-config:$cfgKey"
                    return $hit
                }
            }
        }
    }

    # Tier 4a: Windows Uninstall Registry
    $regHit = Find-DshViaRegistry
    if ($regHit) {
        $regHit['Source'] = 'auto:registry'
        return $regHit
    }

    # Tier 4b: PATH lookup
    foreach ($cmdName in @('dsh.cmd', 'dsh')) {
        $cmds = @(Get-Command -Name $cmdName -CommandType Application -All -ErrorAction SilentlyContinue)
        foreach ($cmd in $cmds) {
            if ($cmd -and $cmd.Source) {
                $hit = Resolve-DshCandidate -CandidatePath $cmd.Source
                if ($hit) {
                    $hit['Source'] = 'auto:path'
                    return $hit
                }
            }
        }
    }

    # Tier 4c: Standard Windows install locations
    $stdDirs = [System.Collections.Generic.List[string]]::new()
    if ($env:LOCALAPPDATA) {
        $stdDirs.Add((Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'DeepSeek Harness'))
        $stdDirs.Add((Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'dsh'))
    }
    if ($env:ProgramFiles) {
        $stdDirs.Add((Join-Path $env:ProgramFiles 'DeepSeek Harness'))
    }
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if ($pf86) {
        $stdDirs.Add((Join-Path $pf86 'DeepSeek Harness'))
    }

    foreach ($dir in $stdDirs) {
        $hit = Resolve-DshFromRoot -RootDir $dir
        if ($hit) {
            $hit['Source'] = 'auto:common-dir'
            return $hit
        }
    }

    return $null
}

function Build-DesktopSyncPatch {
    param(
        [string]$OverrideProvider,
        [string]$OverrideModel,
        [bool]$IncludeDesktopModels
    )

    $dshHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $HOME '.dsh' }
    $desktopPatch = Join-Path (Join-Path (Join-Path $dshHome 'profiles') 'desktop') 'cordis.patch.yml'
    $headlessPatch = Join-Path (Join-Path (Join-Path $dshHome 'profiles') 'headless') 'cordis.patch.yml'

    $patchParts = [System.Collections.Generic.List[string]]::new()
    # Enable local credentials service so headless profile reuses ~/.dsh/.credentials.yaml
    $patchParts.Add("- id: credentials`n  disabled: false")

    $headlessIsCustomized = $false
    if (Test-Path -LiteralPath $headlessPatch) {
        $headlessRaw = (Get-Content -LiteralPath $headlessPatch -Raw).Trim()
        $nonComment = ($headlessRaw -split "`r?`n" | Where-Object { $_ -notmatch '^\s*#' -and -not [string]::IsNullOrWhiteSpace($_) }) -join "`n"
        if ($nonComment -and $nonComment -ne '[]') {
            $headlessIsCustomized = $true
        }
    }

    if ($IncludeDesktopModels -and -not $headlessIsCustomized -and (Test-Path -LiteralPath $desktopPatch)) {
        $lines = Get-Content -LiteralPath $desktopPatch
        $blocks = [System.Collections.Generic.List[string]]::new()
        $cur = [System.Collections.Generic.List[string]]::new()
        foreach ($l in $lines) {
            if ($l -match '^- id:\s*') {
                if ($cur.Count -gt 0) { $blocks.Add(($cur -join "`n")) }
                $cur = [System.Collections.Generic.List[string]]::new()
            }
            if ($cur.Count -gt 0 -or $l -match '^- id:\s*') {
                $cur.Add($l)
            }
        }
        if ($cur.Count -gt 0) { $blocks.Add(($cur -join "`n")) }

        # Copy non-secret provider definitions (llm-pi-ai) and default model unless overridden
        foreach ($blk in $blocks) {
            if ($blk -match '^- id:\s*llm-pi-ai\b') {
                $patchParts.Add($blk)
            } elseif ($blk -match '^- id:\s*agent-default-model\b' -and [string]::IsNullOrWhiteSpace($OverrideProvider) -and [string]::IsNullOrWhiteSpace($OverrideModel)) {
                $patchParts.Add($blk)
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($OverrideProvider) -or -not [string]::IsNullOrWhiteSpace($OverrideModel)) {
        $cfgLines = [System.Collections.Generic.List[string]]::new()
        $cfgLines.Add('- id: agent-default-model')
        $cfgLines.Add('  name: "@deepseek-ai/dsh-agent-default-model"')
        $cfgLines.Add('  config:')
        if (-not [string]::IsNullOrWhiteSpace($OverrideProvider)) {
            $cfgLines.Add("    provider: $OverrideProvider")
        }
        if (-not [string]::IsNullOrWhiteSpace($OverrideModel)) {
            $cfgLines.Add("    model: $OverrideModel")
        }
        $patchParts.Add(($cfgLines -join "`n"))
    }

    if ($patchParts.Count -eq 0) { return $null }
    $content = ($patchParts -join "`n") + "`n"
    $tempFile = Join-Path $env:TEMP ("dsh-subagent-patch-" + [guid]::NewGuid().ToString('N') + '.yml')
    [System.IO.File]::WriteAllText($tempFile, $content, $utf8NoBom)
    return @{ Path = $tempFile; Content = $content }
}

$localConfig = Get-LocalConfig

# Resolve prompt content (PromptFile > Prompt > explicit -Stdin / -Prompt -)
# Note: Never blindly call [Console]::In.ReadToEnd() when IsInputRedirected is true,
# because non-interactive AI agent terminals keep stdin pipes open indefinitely.
$taskText = $null
if ($PromptFile) {
    if (-not (Test-Path -LiteralPath $PromptFile)) {
        [Console]::Error.WriteLine("[dsh-subagent] PromptFile not found: $PromptFile")
        exit 2
    }
    $taskText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $PromptFile).Path, $utf8NoBom)
} elseif ($Stdin.IsPresent -or $Prompt -eq '-') {
    $taskText = [Console]::In.ReadToEnd()
} elseif ($PSBoundParameters.ContainsKey('Prompt') -and -not [string]::IsNullOrWhiteSpace($Prompt)) {
    $taskText = $Prompt
} elseif ($DryRun) {
    $taskText = '[dry-run]'
}

if ([string]::IsNullOrWhiteSpace($taskText)) {
    [Console]::Error.WriteLine("[dsh-subagent] Missing prompt. Provide -Prompt, -PromptFile, or pass -Stdin (or -Prompt -) with piped input.")
    exit 2
}

if (-not (Test-Path -LiteralPath $WorkDir)) {
    [Console]::Error.WriteLine("[dsh-subagent] WorkDir not found: $WorkDir")
    exit 2
}
$resolvedWorkDir = (Resolve-Path -LiteralPath $WorkDir).Path

$dshRuntime = Resolve-DshRuntime -ExplicitRoot $DshRoot -ExplicitBin $DshBin -LocalConfig $localConfig
if (-not $dshRuntime) {
    [Console]::Error.WriteLine("[dsh-subagent] DeepSeek Harness runtime not found. Install DeepSeek Harness, set DSH_SUBAGENT_ROOT, or pass -DshRoot.")
    exit 127
}

# Resolve effective provider/model/proxy (param > env > local.config.json)
$effectiveProvider = $Provider
if ([string]::IsNullOrWhiteSpace($effectiveProvider)) {
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_SUBAGENT_PROVIDER)) {
        $effectiveProvider = $env:DSH_SUBAGENT_PROVIDER
    } elseif ($localConfig.ContainsKey('defaultProvider')) {
        $effectiveProvider = $localConfig['defaultProvider']
    }
}

$effectiveModel = $Model
if ([string]::IsNullOrWhiteSpace($effectiveModel)) {
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_SUBAGENT_MODEL)) {
        $effectiveModel = $env:DSH_SUBAGENT_MODEL
    } elseif ($localConfig.ContainsKey('defaultModel')) {
        $effectiveModel = $localConfig['defaultModel']
    }
}

$effectiveProxy = $null
$proxySource = 'direct'
if (-not [string]::IsNullOrWhiteSpace($Proxy)) {
    $effectiveProxy = if ($Proxy -match '^[a-zA-Z]+://') { $Proxy } else { "http://$Proxy" }
    $proxySource = 'param'
} elseif ($localConfig.ContainsKey('defaultProxy')) {
    $cfgProxy = $localConfig['defaultProxy']
    $effectiveProxy = if ($cfgProxy -match '^[a-zA-Z]+://') { $cfgProxy } else { "http://$cfgProxy" }
    $proxySource = 'local-config'
}

$generatedPatchInfo = $null
try {
    $dshArgs = [System.Collections.Generic.List[string]]::new()
    if ($dshRuntime.Kind -eq 'electron') {
        $dshArgs.Add('--expose-internals')
        $dshArgs.Add($dshRuntime.CliJs)
    }
    $dshArgs.Add('--profile')
    $dshArgs.Add('headless')

    if ($PatchFile) {
        if (-not (Test-Path -LiteralPath $PatchFile)) {
            [Console]::Error.WriteLine("[dsh-subagent] PatchFile not found: $PatchFile")
            exit 2
        }
        $dshArgs.Add('--patch')
        $dshArgs.Add((Resolve-Path -LiteralPath $PatchFile).Path)
    } else {
        $generatedPatchInfo = Build-DesktopSyncPatch -OverrideProvider $effectiveProvider -OverrideModel $effectiveModel -IncludeDesktopModels (-not $NoDesktopSync.IsPresent)
        if ($generatedPatchInfo) {
            $dshArgs.Add('--patch')
            $dshArgs.Add($generatedPatchInfo.Path)
        }
    }

    $dshArgs.Add('--permission-mode')
    $dshArgs.Add($Mode)
    $dshArgs.Add('--approval-policy')
    $dshArgs.Add('never')

    if ($Json) { $dshArgs.Add('--json') }
    if ($SessionId) {
        $dshArgs.Add('--session-id')
        $dshArgs.Add($SessionId)
    }
    if ($AddDir -and $Mode -eq 'workspace-write') {
        foreach ($dir in $AddDir) {
            if (-not [string]::IsNullOrWhiteSpace($dir)) {
                $dshArgs.Add('--add-dir')
                $dshArgs.Add((Resolve-Path -LiteralPath $dir).Path)
            }
        }
    }
    # Read task text from UTF-8 stdin to avoid shell escaping/codepage issues
    $dshArgs.Add('-')

    if ($DryRun) {
        $payload = [ordered]@{
            dryRun               = $true
            runtimeKind          = $dshRuntime.Kind
            runtimeRoot          = $dshRuntime.Root
            runtimePath          = $dshRuntime.DisplayPath
            runtimeSource        = $dshRuntime.Source
            workDir              = $resolvedWorkDir
            mode                 = $Mode
            provider             = if ([string]::IsNullOrWhiteSpace($effectiveProvider)) { $null } else { $effectiveProvider }
            model                = if ([string]::IsNullOrWhiteSpace($effectiveModel)) { $null } else { $effectiveModel }
            desktopSync          = (-not $NoDesktopSync.IsPresent) -and [string]::IsNullOrWhiteSpace($PatchFile)
            generatedPatchPath   = if ($generatedPatchInfo) { $generatedPatchInfo.Path } else { $null }
            generatedPatchLength = if ($generatedPatchInfo) { $generatedPatchInfo.Content.Length } else { 0 }
            generatedPatchText   = if ($generatedPatchInfo) { $generatedPatchInfo.Content } else { $null }
            proxy                = $effectiveProxy
            proxySource          = $proxySource
            timeoutSec           = $TimeoutSec
            args                 = @($dshArgs)
        }
        [Console]::Out.WriteLine(($payload | ConvertTo-Json -Depth 5))
        exit 0
    }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    if ($dshRuntime.Kind -eq 'electron') {
        $psi.FileName = $dshRuntime.ElectronExe
        $psi.Arguments = ($dshArgs | ForEach-Object { Quote-WinArg $_ }) -join ' '
    } else {
        $psi.FileName = $env:ComSpec
        $cmdLine = '"' + $dshRuntime.FallbackCmd + '" ' + (($dshArgs | ForEach-Object { Quote-WinArg $_ }) -join ' ')
        $psi.Arguments = "/d /s /c `"$cmdLine`""
    }
    $psi.WorkingDirectory = $resolvedWorkDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom
    $psi.EnvironmentVariables['ELECTRON_RUN_AS_NODE'] = '1'
    $psi.EnvironmentVariables['DSH_PERMISSION_MODE'] = $Mode

    if ($effectiveProxy) {
        $psi.EnvironmentVariables['HTTP_PROXY'] = $effectiveProxy
        $psi.EnvironmentVariables['HTTPS_PROXY'] = $effectiveProxy
        $psi.EnvironmentVariables['ALL_PROXY'] = $effectiveProxy
        $psi.EnvironmentVariables['NO_PROXY'] = 'localhost,127.0.0.1,::1'
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()

    $bytes = $utf8NoBom.GetBytes($taskText)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.BaseStream.Flush()
    $proc.StandardInput.Close()

    $outTask = $proc.StandardOutput.ReadLineAsync()
    $errTask = $proc.StandardError.ReadLineAsync()
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)

    while ($null -ne $outTask -or $null -ne $errTask) {
        if ([DateTime]::UtcNow -gt $deadline -and -not $proc.HasExited) {
            Stop-ProcessTree -Process $proc
            [Console]::Error.WriteLine("[dsh-subagent] Timeout after ${TimeoutSec}s; process terminated.")
            exit 124
        }
        $didWork = $false
        if ($null -ne $outTask -and $outTask.IsCompleted) {
            $line = $outTask.GetAwaiter().GetResult()
            if ($null -eq $line) { $outTask = $null }
            else { [Console]::Out.WriteLine($line); $outTask = $proc.StandardOutput.ReadLineAsync() }
            $didWork = $true
        }
        if ($null -ne $errTask -and $errTask.IsCompleted) {
            $line = $errTask.GetAwaiter().GetResult()
            if ($null -eq $line) { $errTask = $null }
            else { [Console]::Error.WriteLine($line); $errTask = $proc.StandardError.ReadLineAsync() }
            $didWork = $true
        }
        if (-not $didWork) { Start-Sleep -Milliseconds 30 }
    }

    $proc.WaitForExit()
    exit $proc.ExitCode
} finally {
    if ($generatedPatchInfo -and $generatedPatchInfo.Path) {
        Remove-Item -LiteralPath $generatedPatchInfo.Path -Force -ErrorAction SilentlyContinue
    }
}
