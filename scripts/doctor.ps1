[CmdletBinding()]
param(
    [string]$HomeDir = $HOME,
    [string]$DshRoot,
    [string]$DshBin,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8NoBom

$repoRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).Path
$resolvedHome = if (Test-Path -LiteralPath $HomeDir) { (Resolve-Path -LiteralPath $HomeDir).Path } else { $HomeDir }

$agyPluginDir = Join-Path (Join-Path (Join-Path (Join-Path $resolvedHome '.gemini') 'config') 'plugins') 'dsh-subagent'
$codexSkillDir = Join-Path (Join-Path (Join-Path $resolvedHome '.codex') 'skills') 'dsh-subagent'
$codexTomlPath = Join-Path (Join-Path (Join-Path $resolvedHome '.codex') 'agents') 'dsh-subagent.toml'
$dshSkillDir = Join-Path (Join-Path (Join-Path $resolvedHome '.dsh') 'skills') 'dsh-subagent'

$runnerCandidates = @(
    (Join-Path (Join-Path (Join-Path (Join-Path $agyPluginDir 'skills') 'dsh-subagent') 'scripts') 'invoke-dsh.ps1'),
    (Join-Path (Join-Path $codexSkillDir 'scripts') 'invoke-dsh.ps1'),
    (Join-Path (Join-Path $dshSkillDir 'scripts') 'invoke-dsh.ps1'),
    (Join-Path (Join-Path (Join-Path (Join-Path $repoRoot 'skills') 'dsh-subagent') 'scripts') 'invoke-dsh.ps1')
)
$runnerScript = $runnerCandidates | Where-Object { Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue } | Select-Object -First 1

$dryRunObj = $null
$dryRunError = $null
if ($runnerScript) {
    $psExe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $runnerScript, '-DryRun', '-WorkDir', $repoRoot)
    if (-not [string]::IsNullOrWhiteSpace($DshRoot)) {
        $argsList += @('-DshRoot', $DshRoot)
    }
    if (-not [string]::IsNullOrWhiteSpace($DshBin)) {
        $argsList += @('-DshBin', $DshBin)
    }
    $outText = (& $psExe @argsList 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -eq 0) {
        try {
            $dryRunObj = $outText | ConvertFrom-Json
        } catch {
            $dryRunError = "Failed to parse DryRun JSON: $outText"
        }
    } else {
        $dryRunError = $outText
    }
}

$dshVersion = $null
if ($dryRunObj -and $dryRunObj.runtimeRoot) {
    $dshCmd = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $dryRunObj.runtimeRoot 'resources') 'runtime') 'cli') 'bin') 'dsh.cmd'
    try {
        if (Test-Path -LiteralPath $dshCmd) {
            $dshVersion = (& cmd.exe /d /s /c "`"$dshCmd`" --version" 2>&1 | Out-String).Trim()
        } elseif ($dryRunObj.runtimeKind -eq 'cmd' -and $dryRunObj.runtimePath) {
            $dshVersion = (& cmd.exe /d /s /c "`"$($dryRunObj.runtimePath)`" --version" 2>&1 | Out-String).Trim()
        }
    } catch {
        $dshVersion = "check-failed: $($_.Exception.Message)"
    }
}

$dshHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $resolvedHome '.dsh' }
$credExists = Test-Path -LiteralPath (Join-Path $dshHome '.credentials.yaml')
$desktopPatchExists = Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $dshHome 'profiles') 'desktop') 'cordis.patch.yml')

$agyValidateStatus = 'skipped'
if ((Test-Path -LiteralPath $agyPluginDir) -and (Get-Command agy -ErrorAction SilentlyContinue)) {
    $valOut = (& agy plugin validate $agyPluginDir --strict 2>&1 | Out-String).Trim()
    $agyValidateStatus = if ($LASTEXITCODE -eq 0) { 'ok' } else { "failed: $valOut" }
}

$report = [ordered]@{
    name        = 'dsh-subagent'
    powershell  = $PSVersionTable.PSVersion.ToString()
    homeDir     = $resolvedHome
    cli         = [ordered]@{
        found          = [bool]($null -ne $dryRunObj -and $dryRunObj.runtimePath)
        runtimeKind    = if ($dryRunObj) { $dryRunObj.runtimeKind } else { $null }
        runtimeRoot    = if ($dryRunObj) { $dryRunObj.runtimeRoot } else { $null }
        runtimePath    = if ($dryRunObj) { $dryRunObj.runtimePath } else { $null }
        runtimeSource  = if ($dryRunObj) { $dryRunObj.runtimeSource } else { $null }
        version        = $dshVersion
        credentials    = $credExists
        desktopProfile = $desktopPatchExists
        proxy          = if ($dryRunObj) { $dryRunObj.proxy } else { $null }
        proxySource    = if ($dryRunObj) { $dryRunObj.proxySource } else { $null }
        error          = $dryRunError
    }
    hosts       = [ordered]@{
        agy   = [ordered]@{
            installed = (Test-Path -LiteralPath (Join-Path $agyPluginDir 'plugin.json') -ErrorAction SilentlyContinue)
            path      = $agyPluginDir
            validate  = $agyValidateStatus
        }
        codex = [ordered]@{
            skillInstalled = (Test-Path -LiteralPath (Join-Path $codexSkillDir 'SKILL.md') -ErrorAction SilentlyContinue)
            agentInstalled = (Test-Path -LiteralPath $codexTomlPath -ErrorAction SilentlyContinue)
            skillPath      = $codexSkillDir
            agentPath      = $codexTomlPath
        }
        dsh   = [ordered]@{
            skillInstalled = (Test-Path -LiteralPath (Join-Path $dshSkillDir 'SKILL.md') -ErrorAction SilentlyContinue)
            skillPath      = $dshSkillDir
        }
    }
}

if ($Json) {
    [Console]::Out.WriteLine(($report | ConvertTo-Json -Depth 6))
    exit 0
}

Write-Host "=== dsh-subagent doctor ===" -ForegroundColor Cyan
Write-Host "PowerShell : $($report.powershell)"
if ($report.cli.found) {
    Write-Host "DSH CLI    : OK ($($report.cli.version)) [$($report.cli.runtimeKind) / $($report.cli.runtimeSource)]" -ForegroundColor Green
    Write-Host "  Root     : $($report.cli.runtimeRoot)"
    Write-Host "  Creds    : $(if ($report.cli.credentials) { 'found (~/.dsh/.credentials.yaml)' } else { 'missing (configure in DeepSeek Harness desktop)' })"
    Write-Host "  Desktop  : $(if ($report.cli.desktopProfile) { 'found (auto-sync enabled)' } else { 'not found' })"
    Write-Host "  Network  : $(if ($report.cli.proxy) { "$($report.cli.proxy) [$($report.cli.proxySource)]" } else { "direct [$($report.cli.proxySource)]" })"
} else {
    Write-Host "DSH CLI    : NOT FOUND" -ForegroundColor Red
    Write-Host "  Detail   : $($report.cli.error)" -ForegroundColor Yellow
    Write-Host "  Next     : Install DeepSeek Harness, set DSH_SUBAGENT_ROOT, or re-run install.ps1 -DshRoot <dir>" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Installed Hosts ($resolvedHome):" -ForegroundColor Cyan
Write-Host ("  AGY   : {0} (validate: {1})" -f $(if ($report.hosts.agy.installed) { 'INSTALLED' } else { 'not installed' }), $report.hosts.agy.validate)
Write-Host ("  Codex : skill={0}, agent.toml={1}" -f $(if ($report.hosts.codex.skillInstalled) { 'INSTALLED' } else { 'missing' }), $(if ($report.hosts.codex.agentInstalled) { 'INSTALLED' } else { 'missing' }))
Write-Host ("  DSH   : skill={0}" -f $(if ($report.hosts.dsh.skillInstalled) { 'INSTALLED' } else { 'missing' }))
