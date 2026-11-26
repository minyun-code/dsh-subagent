# dsh-subagent

> [中文文档](./README.md) | Windows-First | Zero Hardcoding | Supports Antigravity (AGY), OpenAI Codex & DeepSeek Harness (DSH)

A standalone, portable wrapper that turns the local **DeepSeek Harness Headless CLI (`dsh --profile headless`)** into a sandboxed subagent and skill across **Antigravity (AGY)**, **OpenAI Codex**, and **DeepSeek Harness (DSH)** — with zero build steps and one-sentence AI installation.

## One-Sentence AI Installation

Paste either prompt into **AGY**, **Codex**, or **DSH**:

```text
Fetch and follow the instructions in https://raw.githubusercontent.com/minyun-code/dsh-subagent/main/INSTALL.md to install dsh-subagent for the current host.
```

Or clone-first (helpful behind restricted networks):

```text
Clone https://github.com/minyun-code/dsh-subagent.git, read INSTALL.md, and install dsh-subagent for the current host.
```

## Manual Installation (Windows PowerShell)

```powershell
git clone --depth 1 https://github.com/minyun-code/dsh-subagent.git
cd dsh-subagent

# Install for a specific host: agy | codex | dsh | all
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Target agy

# Optional: persist a custom DeepSeek Harness install directory into local.config.json
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Target all -DshRoot "D:\path\to\dsh"
```

Use `-Link` during local development to install via NTFS Directory Junctions (no Administrator privileges required).

## Host Adapter Matrix

| Target Host | Native Package Type | Install Location | Notes |
| :--- | :--- | :--- | :--- |
| **Antigravity (AGY)** | Native Plugin | `~/.gemini/config/plugins/dsh-subagent/` | Includes `plugin.json`, `agents/dsh-subagent.md`, `skills/dsh-subagent/`, and `rules/AGENTS.md`; passes `agy plugin validate --strict` |
| **OpenAI Codex** | Skill + Native TOML Subagent | `~/.codex/skills/dsh-subagent/`<br>`~/.codex/agents/dsh-subagent.toml` | Self-contained PowerShell runner + rendered TOML subagent so Codex can delegate to DSH natively |
| **DeepSeek Harness (DSH)** | Zero-Build Skill | `~/.dsh/skills/dsh-subagent/` | Pure `SKILL.md` + scripts; zero build, never mutates `cordis.patch.yml` |

## Key Features

- **Zero hardcoding & 4-tier runtime discovery**: `-DshRoot`/`-DshBin` → `DSH_SUBAGENT_ROOT` / `DSH_APP_DIR` / `DSH_BIN` → `local.config.json` → Windows Uninstall Registry, `PATH`, and common install folders. Prefers DeepSeek Harness's bundled Electron/Node runtime (`ELECTRON_RUN_AS_NODE=1`) so host Node.js / `nvm` versions remain untouched.
- **Automatic Desktop profile & credential sync**: Generates an ephemeral `--patch` YAML syncing `llm-pi-ai`, `agent-default-model`, and `credentials` from `~/.dsh/profiles/desktop/cordis.patch.yml`, cleaning up automatically after execution.
- **Task-tiered sandbox**: Defaults to `-Mode read-only`, allows `-Mode workspace-write` only when explicitly requested, enforces `--approval-policy never`, and blocks `danger-full-access`.
- **Direct connection by default & Windows resilience**: Direct network by default (optional `-Proxy`), UTF-8 no-BOM stdin transport, process-tree timeout termination (exit code `124`), and `-Json` / `-SessionId` multi-turn session continuation.
- **Dry-run & diagnostics**: Built-in `-DryRun`, `scripts/doctor.ps1`, and offline `tests/smoke-test.ps1`.

## Diagnostics, Testing & Uninstall

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\doctor.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke-test.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Uninstall -Target agy
```

## License

[MIT License](./LICENSE)
