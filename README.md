# dsh-subagent

> [English Documentation](./README.en.md) | Windows-First | 零硬编码 | 支持 Antigravity (AGY) / Codex / DeepSeek Harness (DSH)

将本地 **DeepSeek Harness Headless CLI (`dsh --profile headless`)** 封装为轻量、零耦合、沙箱隔离的可移植子 Agent 与通用技能（Skill），让 **Antigravity (AGY)**、**Codex**、**DeepSeek Harness (DSH)** 均可通过一句话安装并委派中文技术分析、独立调研、架构方案对比、第二意见审查及定向代码修改任务。

## 一句话让 AI 自动安装

直接把下面任意一句话发给你的 **AGY / Codex / DSH**：

```text
请读取并按步骤执行 https://raw.githubusercontent.com/minyun-code/dsh-subagent/main/INSTALL.md，为当前环境安装 dsh-subagent。
```

若当前网络不方便直连 `raw.githubusercontent.com`，可直接发送：

```text
请克隆 https://github.com/minyun-code/dsh-subagent.git 并阅读其中的 INSTALL.md，为当前环境安装 dsh-subagent。
```

如需同时安装到本机全部三端，只需在句尾补充「安装到全部宿主（`-Target all`）」。

## 手动安装（PowerShell）

```powershell
git clone --depth 1 https://github.com/minyun-code/dsh-subagent.git
cd dsh-subagent

# 安装到指定宿主（agy / codex / dsh / all）
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Target agy

# 若 DeepSeek Harness 位于自定义目录，可一并持久化路径
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Target all -DshRoot "D:\path\to\dsh"
```

本地开发调试可使用 `-Link` 创建 NTFS 目录联接（无需管理员权限）。

## 三端落盘形态

| 目标宿主 | 安装形态 | 落盘位置 | 说明 |
| :--- | :--- | :--- | :--- |
| **Antigravity (AGY)** | 原生完整插件 | `~/.gemini/config/plugins/dsh-subagent/` | 包含 `plugin.json`、`agents/dsh-subagent.md`、`skills/dsh-subagent/`、`rules/AGENTS.md`，可直接通过 `agy plugin validate --strict` |
| **OpenAI Codex** | Skill + 原生子 Agent | `~/.codex/skills/dsh-subagent/`<br>`~/.codex/agents/dsh-subagent.toml` | 自包含运行脚本 + 自动渲染真实路径的 TOML 子 Agent 定义，让 Codex 直接委派 DSH |
| **DeepSeek Harness (DSH)** | 免构建原生 Skill | `~/.dsh/skills/dsh-subagent/` | 纯 `SKILL.md` + PowerShell 脚本，零构建、不侵入 `cordis.patch.yml` |

## 核心特性

- **零硬编码与四级运行时发现**：按 `显式参数 -DshRoot/-DshBin` → `环境变量 DSH_SUBAGENT_ROOT / DSH_APP_DIR / DSH_BIN` → `local.config.json` → `Windows 注册表 Uninstall / PATH / 常见目录` 顺序自动探测；优先直连 DeepSeek Harness 内置 Electron/Node 运行时（`ELECTRON_RUN_AS_NODE=1`），完全隔离宿主机 `nvm` / Node.js 环境。
- **桌面端模型与凭据无感同步**：自动通过临时 `--patch` 同步 `~/.dsh/profiles/desktop/cordis.patch.yml` 的 Provider / 默认模型并启用 `credentials` 服务（复用 `~/.dsh/.credentials.yaml`），执行完毕自动清理临时 patch，也支持 `-Provider` / `-Model` / `-PatchFile` / `-NoDesktopSync` 灵活控制。
- **任务分级沙箱边界**：默认 `-Mode read-only`，仅在明确授权修改文件时使用 `-Mode workspace-write`，始终传入 `--approval-policy never` 避免无头挂起，禁止 `danger-full-access`。
- **国内端点默认直连 + Windows 稳定性**：默认不强制注入代理（按需传 `-Proxy`）、UTF-8 无 BOM stdin 传递中文提示词、硬超时进程树强杀（退出码 `124`）、支持 `-Json` / `-SessionId` 多轮续跑。
- **无消耗自检与离线测试**：内置 `-DryRun`、`scripts/doctor.ps1` 与 `tests/smoke-test.ps1`。

## 前置依赖

- Windows 10 / 11（PowerShell 5.1 或 PowerShell 7+）
- 本地已安装并配置好模型凭据的 **DeepSeek Harness** 桌面端（凭据保存于 `~/.dsh/.credentials.yaml`）

## 自检、测试与卸载

```powershell
# 运行环境体检
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\doctor.ps1

# 运行离线自动化烟雾测试（不消耗 API 额度）
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke-test.ps1

# 卸载指定宿主
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Uninstall -Target agy
```

## 开源协议

[MIT License](./LICENSE)
