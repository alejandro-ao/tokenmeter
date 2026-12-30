![Tokenmeter: live token usage for Codex, Claude Code, Pi and Tau (sample data)](docs/header.png)

# Tokenmeter

Native Mac menu bar app showing token usage across Codex, Claude Code, Pi and Tau. Live, local, no network.

## Build

Needs macOS 26 on Apple silicon, Xcode, and Homebrew's `zstd` (`brew install zstd`; linked statically, only needed to build).

```bash
Tools/make-app.sh && mkdir -p ~/Applications && cp -R dist/Tokenmeter.app ~/Applications/
```

Tests: `swift test`. Render every page to PNG: `Tokenmeter --snapshot <folder>`. Other database: `--db <path>`.

## How it works

- Watches the agents' session folders and reads only what was appended.
- History lives in `~/Library/Application Support/Tokenmeter/usage.sqlite3`. **It is the only copy**: agents delete old logs, so rows are never removed and the file can't be fully rebuilt. Back it up.
- Reads usage counts, model, folder name and time. Never stores prompts or replies.

## Counting rules

- Total = input + output + cache reads + cache writes. Reasoning is part of output, so it isn't added.
- Codex: usage is the change in its cumulative counters. Forked sessions replay their parent's counters; those count once.
- Claude Code: streaming writes several snapshots per message; the largest counts.
- Claude worktrees count toward the repo they came from.
- Costs are only what agents logged (currently just Pi). No price estimates.
- "Recovered" days come from an old tokenlog report (`Tools/recover_from_report.py`); they have totals but no breakdown.

## Licence

[MIT](LICENSE)
