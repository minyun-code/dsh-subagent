[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$repoRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).Path
$runnerPs1 = Join-Path (Join-Path (Join-Path (Join-Path $repoRoot 'skills') 'dsh-subagent') 'scripts') 'invoke-dsh.ps1'
$installPs1 = Join-Path (Join-Path $repoRoot 'scripts') 'install.ps1'
$psExe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }

$passed = 0
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw "ASSERTION FAILED: $Message"
    }
    $script:passed++
    Write-Host "  [PASS] $Message" -ForegroundColor Green
}

Write-Host "=== dsh-subagent smoke tests ===" -ForegroundColor Cyan

# 1. PowerShell AST syntax check across all .ps1 files
$psFiles = Get-ChildItem -Path $repoRoot -Filter '*.ps1' -Recurse
foreach ($f in $psFiles) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    Assert-True ($errors.Count -eq 0) "Syntax valid: $($f.Name)"
}

# 2. Validate plugin.json
$pluginManifest = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'plugin.json'), $utf8NoBom) | ConvertFrom-Json
Assert-True ($pluginManifest.name -eq 'dsh-subagent') "plugin.json name is dsh-subagent"
Assert-True ($pluginManifest.repository -eq 'https://github.com/minyun-code/dsh-subagent') "plugin.json repository matches minyun-code"

# 3. Create temp sandbox with fake DSH Electron layout, fake DSH_HOME, and fake HOME
$sandbox = Join-Path $env:TEMP ("dsh-subagent-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null
$prevDshHome = $env:DSH_HOME
try {
    $fakeHome = Join-Path $sandbox 'home'
    $fakeWorkDir = Join-Path $sandbox 'workspace'
    $fakeDshApp = Join-Path $sandbox 'dsh-app'
    $fakeDshRes = Join-Path $fakeDshApp 'resources'
    $fakeDshHome = Join-Path $sandbox 'fake-dsh-home'
    $fakeDesktopProfile = Join-Path $fakeDshHome 'profiles\desktop'
    New-Item -ItemType Directory -Path $fakeHome, $fakeWorkDir, $fakeDshRes, $fakeDesktopProfile -Force | Out-Null

    [System.IO.File]::WriteAllText((Join-Path $fakeDshApp 'DeepSeek Harness.exe'), 'stub', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $fakeDshRes 'app.asar'), 'stub', $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $fakeDesktopProfile 'cordis.patch.yml'), @"
- id: llm-pi-ai
  name: "@deepseek-ai/dsh-llm-pi-ai"
  config:
    providers: []
- id: agent-default-model
  name: "@deepseek-ai/dsh-agent-default-model"
  config:
    provider: deepseek
    model: deepseek-reasoner
"@, $utf8NoBom)

    $env:DSH_HOME = $fakeDshHome

    # 3a. Security guardrail: danger-full-access must be rejected
    $null = & $psExe -NoProfile -ExecutionPolicy Bypass -File $runnerPs1 -DshRoot $fakeDshApp -WorkDir $fakeWorkDir -Mode 'danger-full-access' -Prompt 'hi' -DryRun 2>&1
    Assert-True ($LASTEXITCODE -ne 0) "Rejects danger-full-access mode"

    # 3b. Missing prompt exits fast with code 2 (must not hang on open stdin pipe)
    $null = & $psExe -NoProfile -ExecutionPolicy Bypass -File $runnerPs1 -DshRoot $fakeDshApp -WorkDir $fakeWorkDir 2>&1
    Assert-True ($LASTEXITCODE -eq 2) "Missing prompt exits fast with code 2"

    # 3b2. Explicit -Stdin reads piped input cleanly
    $stdinJson = ('hello from pipe' | & $psExe -NoProfile -ExecutionPolicy Bypass -File $runnerPs1 -DshRoot $fakeDshApp -WorkDir $fakeWorkDir -Stdin -DryRun | Out-String)
    Assert-True ($LASTEXITCODE -eq 0 -and ($stdinJson | ConvertFrom-Json).dryRun -eq $true) "Explicit -Stdin reads piped input"

    # 3c. DryRun builds desktop sync patch and cleans up temp patch file in finally
    $dryJson = (& $psExe -NoProfile -ExecutionPolicy Bypass -File $runnerPs1 -DshRoot $fakeDshApp -WorkDir $fakeWorkDir -Mode 'read-only' -Prompt 'hello' -DryRun | Out-String)
    Assert-True ($LASTEXITCODE -eq 0) "DryRun succeeds with explicit -DshRoot"
    $dry = $dryJson | ConvertFrom-Json
    Assert-True ($dry.runtimeKind -eq 'electron') "Detects Electron direct runtime"
    Assert-True ($dry.runtimeSource -eq 'param:DshRoot') "Tier 1 runtimeSource is 'param:DshRoot'"
    Assert-True ($dry.args -contains '--approval-policy' -and $dry.args -contains 'never') "Enforces --approval-policy never"
    Assert-True ($dry.generatedPatchText.Contains('id: credentials')) "Desktop sync patch enables credentials service"
    Assert-True ($dry.generatedPatchText.Contains('id: llm-pi-ai')) "Desktop sync patch copies llm-pi-ai provider block"
    Assert-True ($dry.generatedPatchText.Contains('deepseek-reasoner')) "Desktop sync patch inherits desktop default model"
    Assert-True (-not (Test-Path -LiteralPath $dry.generatedPatchPath)) "Temp generated patch file is cleaned up after run"
    Assert-True ($dry.proxySource -eq 'direct') "Defaults to direct connection without proxy"

    # 3d. DryRun with explicit Provider/Model override + SessionId + Json
    $ovJson = (& $psExe -NoProfile -ExecutionPolicy Bypass -File $runnerPs1 -DshRoot $fakeDshApp -WorkDir $fakeWorkDir -Mode 'workspace-write' -Provider 'openai' -Model 'custom-m' -SessionId 'sess_99' -Json -Prompt 'edit' -DryRun | Out-String)
    Assert-True ($LASTEXITCODE -eq 0) "DryRun with overrides succeeds"
    $ov = $ovJson | ConvertFrom-Json
    Assert-True ($ov.args -contains '--session-id' -and $ov.args -contains 'sess_99') "Passes --session-id"
    Assert-True ($ov.args -contains '--json') "Passes --json"
    Assert-True ($ov.generatedPatchText.Contains('provider: openai') -and $ov.generatedPatchText.Contains('model: custom-m')) "Overrides provider and model in generated patch"

    # 4. Sandbox install.ps1 -Target all + local.config.json persistence + uninstall
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -Target all -HomeDir $fakeHome -DshRoot $fakeDshApp -SkipDoctor | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "install.ps1 -Target all succeeds in sandbox"

    $agyPlugin = Join-Path $fakeHome '.gemini\config\plugins\dsh-subagent'
    $codexSkill = Join-Path $fakeHome '.codex\skills\dsh-subagent'
    $codexToml = Join-Path $fakeHome '.codex\agents\dsh-subagent.toml'
    $dshSkill = Join-Path $fakeHome '.dsh\skills\dsh-subagent'

    Assert-True (Test-Path -LiteralPath (Join-Path $agyPlugin 'plugin.json')) "AGY plugin.json installed"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyPlugin 'agents\dsh-subagent.md')) "AGY agent installed"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyPlugin 'skills\dsh-subagent\local.config.json')) "AGY local.config.json written"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $agyPlugin 'tests'))) "AGY plugin excludes repo tests/"
    Assert-True (Test-Path -LiteralPath (Join-Path $codexSkill 'SKILL.md')) "Codex skill installed"
    Assert-True (Test-Path -LiteralPath $codexToml) "Codex native agent TOML installed"
    Assert-True (Test-Path -LiteralPath (Join-Path $dshSkill 'SKILL.md')) "DSH skill installed"

    $tomlText = [System.IO.File]::ReadAllText($codexToml, $utf8NoBom)
    Assert-True (-not $tomlText.Contains('{{RUNNER_CMD_PATH}}')) "Codex TOML placeholder rendered"
    Assert-True ($tomlText.Contains('invoke-dsh.cmd')) "Codex TOML points to installed invoke-dsh.cmd"

    # Installed runner resolves Tier 3 local.config.json
    $installedRunner = Join-Path $codexSkill 'scripts\invoke-dsh.ps1'
    $tier3Json = (& $psExe -NoProfile -ExecutionPolicy Bypass -File $installedRunner -WorkDir $fakeWorkDir -Prompt 'test' -DryRun | Out-String)
    Assert-True ($LASTEXITCODE -eq 0) "Installed runner resolves Tier 3 local.config.json"
    $tier3 = $tier3Json | ConvertFrom-Json
    Assert-True ($tier3.runtimeSource -eq 'local-config:dshRoot') "Tier 3 runtimeSource is 'local-config:dshRoot'"

    # Upgrade preserves local.config.json
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -Target all -HomeDir $fakeHome -SkipDoctor | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Re-running install.ps1 (upgrade) succeeds"
    Assert-True (Test-Path -LiteralPath (Join-Path $codexSkill 'local.config.json')) "Upgrade preserves local.config.json"

    # Uninstall cleans all three hosts
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $installPs1 -Uninstall -Target all -HomeDir $fakeHome -SkipDoctor | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "install.ps1 -Uninstall -Target all succeeds"
    Assert-True (-not (Test-Path -LiteralPath $agyPlugin)) "AGY plugin removed"
    Assert-True (-not (Test-Path -LiteralPath $codexSkill)) "Codex skill removed"
    Assert-True (-not (Test-Path -LiteralPath $codexToml)) "Codex agent TOML removed"
    Assert-True (-not (Test-Path -LiteralPath $dshSkill)) "DSH skill removed"

    Write-Host "`nAll $passed smoke test assertions passed!" -ForegroundColor Green
} finally {
    $env:DSH_HOME = $prevDshHome
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
}
