# DSH Subagent Routing Rules

This environment provides the `dsh-subagent` plugin, wrapping the local DeepSeek Harness headless CLI (`dsh --profile headless`) for cost-efficient Chinese technical analysis, independent research, alternative design comparison, second-opinion review, and scoped coding tasks.

## When to Delegate

1. **Explicit-first policy**: Do NOT invoke `dsh-subagent` unsolicited on routine or trivial tasks to avoid unnecessary latency and external quota consumption.
2. **Delegate when requested or clearly valuable**:
   - The user explicitly asks to use DSH / DeepSeek Harness (e.g., "用 dsh 调研一下", "让 dsh-subagent 给出备选方案").
   - The user requests a second opinion, cross-review, or parallel multi-agent comparison.
   - For major architectural decisions or high-risk reviews, you may briefly suggest delegating a second opinion to `dsh-subagent` before invoking it.
3. **Prefer `invoke_subagent`**: Dispatch via `invoke_subagent` with `TypeName: "dsh-subagent"` so verbose diagnostic stderr stays outside the main conversation context.

## Security & Runtime Isolation Guardrails

- **Task-tiered sandbox**:
  - Analysis, review, research, and planning tasks MUST use `-Mode read-only` (the default).
  - Code modification or bug-fix tasks may use `-Mode workspace-write` ONLY when the user explicitly requests file changes.
  - NEVER pass or attempt `danger-full-access`.
- **Runtime isolation**: Always invoke through the plugin's bundled `invoke-dsh.cmd` wrapper. NEVER run `nvm use` or alter the host Node.js environment to run DSH.
