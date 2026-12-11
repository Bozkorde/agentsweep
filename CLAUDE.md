# AgentSweep — project rules

macOS menu-bar app + CLI that watches the disk residue AI coding agents leave behind (session logs, caches, worktrees, simulators, build output, runaway logs), shows size and weekly growth per tool, warns on fast-growing files, and cleans up safely. Open source (MIT), intended for a public GitHub repo later.

Brain page: ~/workspace/brain/projects/agentsweep.md (status, decisions, `## Validate`). Read it at start.

## Rules
- Swift Package: `AgentSweepCore` (library: scanning, rules, growth, cleanup planning), `agentsweep` (CLI), `AgentSweepApp` (SwiftUI MenuBarExtra). Core has no UI code; the app and the CLI only call Core.
- Read-only by default. Cleanup never deletes permanently: it moves items to the Trash (`FileManager.trashItem`), only after explicit per-item confirmation, and only for paths a rule marks safe.
- Never touch the real home folder in tests: every test runs against a temporary fake home built by the test.
- No network access of any kind (no telemetry, no update checks, no analytics).
- No personal data in the repo: no real user names, absolute home paths, machine names or emails in code, tests, docs or fixtures. Paths are written relative to `~` / `$HOME`.
- Agent path rules live in one data file (e.g. `Sources/AgentSweepCore/Rules/agents.json`) so contributors can add tools without code changes; each rule cites where the path comes from (tool docs or observed default) in a comment field.
- English for code, README and docs; README may add a Turkish section.
- Workflow (owner decision 2026-12-11): private GitHub repo `Bozkorde/agentsweep`. Each task works on its own branch and opens a PR; CI runs the Validate commands. Do not make the repo public and do not merge into main: publishing and merge stay with the owner/Abidin.
