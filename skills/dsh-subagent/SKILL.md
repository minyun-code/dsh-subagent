---
name: dsh-subagent
description: >-
  Use this skill when delegating Chinese technical analysis, independent research,
  alternative design comparison, second-opinion review, or scoped coding tasks to
  the local DeepSeek Harness headless CLI (dsh --profile headless) on Windows, or
  when resuming a DSH session and diagnosing DSH CLI setup.
---

# DeepSeek Harness (DSH) Subagent Runbook

将中文技术分析、独立调研、多架构方案对比、第二意见审查或定向代码修改委派给本地 DeepSeek Harness Headless CLI（`dsh --profile headless`）。本技能自带零硬编码的 Windows PowerShell 包装脚本 [scripts/invoke-dsh.cmd](./scripts/invoke-dsh.cmd)，自动探测本地 DeepSeek Harness 安装路径并优先直连其内置 Electron/Node 运行时（完全隔离宿主机 `nvm` / Node.js 版本），同时无感复用桌面端模型配置与 `~/.dsh/.credentials.yaml` 凭据。

## Preferred Execution Path

- 在 **Antigravity (AGY)** 中：优先通过 `invoke_subagent` 调用 `TypeName: "dsh-subagent"`，让冗长诊断 stderr 隔离在子会话上下文中，并支持与其它子 Agent 并行执行。
- 在 **Codex / DeepSeek Harness (DSH)** 或命令行中：直接调用当前 `SKILL.md` 同目录下的 [scripts/invoke-dsh.cmd](./scripts/invoke-dsh.cmd)（或 `scripts/invoke-dsh.ps1`）。

### Locate Wrapper Script Dynamically

不要硬编码盘符或用户名。按当前宿主解析 `invoke-dsh.cmd` 路径（优先取当前 `SKILL.md` 所在目录的 `scripts\invoke-dsh.cmd`）：

```powershell
$runner = @(
  (Join-Path $HOME '.gemini\config\plugins\dsh-subagent\skills\dsh-subagent\scripts\invoke-dsh.cmd'),
  (Join-Path $HOME '.codex\skills\dsh-subagent\scripts\invoke-dsh.cmd'),
  (Join-Path $HOME '.dsh\skills\dsh-subagent\scripts\invoke-dsh.cmd')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
```

## Wrapper Parameters (`invoke-dsh.cmd`)

| Parameter | Default | Description |
| :--- | :--- | :--- |
| `-WorkDir <path>` | 当前目录 | 目标工作区路径（DSH headless 将 `workspaceRoot` 绑定至当前工作目录）。 |
| `-Mode <read-only\|workspace-write>` | `read-only` | 权限沙箱预设（`--permission-mode`）。禁止 `danger-full-access`，始终传入 `--approval-policy never` 避免无头挂起。 |
| `-Prompt <string>` | — | 单行短提示词（经 UTF-8 stdin `-` 传入）；传 `-` 或搭配 `-Stdin` 可从管道读取。 |
| `-PromptFile <path>` | — | 多行或中文提示词推荐方式（UTF-8 无 BOM 文件）。 |
| `-Provider <id>` / `-Model <id>` | 自动同步 DSH 桌面端配置 | 可选 Provider / Model 覆盖（默认通过临时 `--patch` 自动同步 `~/.dsh/profiles/desktop/cordis.patch.yml` 并启用 `credentials` 服务）。 |
| `-PatchFile <path>` / `-NoDesktopSync` | 自动桌面同步 | 传入自定义 Cordis patch YAML 或关闭桌面端模型自动同步。 |
| `-SessionId <id>` | — | 续跑已有持久化 DSH 会话（`--session-id`）。 |
| `-Json` | `false` | 以 NDJSON 格式在 stdout 输出运行事件（`--json`）。 |
| `-AddDir <path[]>` | — | `workspace-write` 模式下额外放行的可写目录（`--add-dir`）。 |
| `-DshRoot <dir>` / `-DshBin <path>` | 自动探测 | 显式指定 DeepSeek Harness 安装根目录或 `dsh.cmd`（优先级高于环境变量 `DSH_SUBAGENT_ROOT`、`local.config.json` 与注册表/PATH 探测）。 |
| `-Proxy <url>` | 直连（不强制走代理） | 可选单次代理覆盖（默认直连，最适合国内端点；使用海外第三方模型时按需指定）。 |
| `-TimeoutSec <int>` | `600` | 硬超时秒数；超时强杀整个进程树并以 `124` 退出。 |
| `-DryRun` | `false` | 仅输出解析后的运行时路径、临时 patch 摘要与参数数组 JSON，不发起模型请求。 |

## Recommended Invocation Pattern (UTF-8 Safe)

对于多行任务描述、中文提示词或含引号/特殊字符的指令，务必写入 UTF-8 无 BOM 临时文件并通过 `-PromptFile` 传入，执行后清理临时文件：

```powershell
$promptFile = Join-Path $env:TEMP ("dsh-prompt-" + [guid]::NewGuid().ToString("N") + ".txt")
[System.IO.File]::WriteAllText($promptFile, @"
分析当前项目的状态管理架构，给出两套可落地的重构方案对比（含改动成本与回滚风险）。
"@, [System.Text.UTF8Encoding]::new($false))
try {
  & $runner `
    -WorkDir "D:\path\to\repo" `
    -Mode read-only `
    -PromptFile $promptFile
} finally {
  Remove-Item -LiteralPath $promptFile -Force -ErrorAction SilentlyContinue
}
```

### Multi-Turn Session Resume

首次传入 `-Json` 提取 `sessionId`，后续续跑同一会话：

```powershell
& $runner -WorkDir "D:\path\to\repo" -Mode read-only -SessionId "<session_id>" -PromptFile $promptFile
```

## Guardrails

1. **Task-tiered sandbox**：调研、分析、方案对比与代码审查必须使用 `-Mode read-only`；仅在用户明确要求改动代码文件时使用 `-Mode workspace-write`；严禁尝试绕过沙箱。
2. **Runtime isolation**：切勿运行 `nvm use` 或切换宿主机 Node.js 版本；DeepSeek Harness 内置独立 Electron/Node 24 运行时。

## Troubleshooting

- **找不到 DeepSeek Harness 运行时**：运行 `-DryRun` 查看四级探测详情；若应用安装在非注册表记录的绿色目录，可通过 `-DshRoot`、`DSH_SUBAGENT_ROOT` 或安装目录旁 `local.config.json` 配置 `{"dshRoot": "D:\\app\\dsh"}`。
- **API Key / 模型路由报错**：打开 DeepSeek Harness 桌面端检查模型配置与凭据（保存在 `~/.dsh/.credentials.yaml`），或运行 `dsh --profile headless --dump-config` 排查生效配置。
- **使用海外 Provider 网络超时**：默认直连，如需走代理请传入 `-Proxy http://127.0.0.1:7897`。
