# OpenCode V2 + Gemini Adapter

Instructions in `~/.claude/CLAUDE.md`, project `CLAUDE.md`, and `.claude/skills/*` were written for Claude Code. Apply these equivalents when running on OpenCode V2:

## Tool Mapping

- `EnterWorktree({ path })` -> call `tools.opencode.session.move({ directory: path })` via `execute` (after creating the worktree, e.g. `pnpm worktree:bootstrap <name>`). Do not run destination-dependent tools in the same `execute` call.
- `Bash` -> `shell`. Use `background: true` instead of `run_in_background`; wait for `<background-result>` instead of polling or using `Monitor`.
- `AskUserQuestion` -> `question`.
- `TaskCreate` / `TaskUpdate` / `TodoWrite` -> `todowrite`.
- `Agent` / `Task` -> `subagent`.
- `WebFetch` / `WebSearch` -> `webfetch` / `websearch`.

## Model Rules (Non-Claude Models)

- Never pass Claude-only model aliases (`opus`, `sonnet`, `haiku`, `fable`) to `subagent` unless the user explicitly asks for them. Omit `model` to inherit the active model, or look up exact `providerID/modelID` values first.
- Skills that shell out to the `claude` CLI or hardcode Claude-only model councils (e.g. `climbing-the-hill-ui`) still invoke `claude` unless adapted; mention this before launching them.

## Verification Hook Parity

- OpenCode V2 does not run a blocking `Stop` hook on turn end. When working in a repository with `.claude/hooks/check-turn.mjs` (such as `centinel-v2`), explicitly run the repo's impacted typecheck and lint checks on changed files before finishing a coding turn (`bash scripts/dev/typecheck-impacted.sh <files>`, `pnpm lint:changed`, `pnpm check`).
