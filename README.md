# AgentSweep

**The watchdog for the mess AI coding agents leave on your Mac.**

AI coding agents and their tools quietly leave things on disk: session transcripts, logs,
caches, git worktrees with their own `node_modules`, simulator devices, build output. Some of
it grows without limit. A single runaway log can reach well over 100 GB before anyone looks.

AgentSweep is a macOS menu-bar app and a command-line tool that:

- **knows where agents put things**: Claude Code, the Claude desktop app, Codex, Gemini CLI,
  Antigravity, Cursor, Orca, Xcode DerivedData, the iOS Simulator, npm, pnpm, Yarn, Bun, Homebrew,
  plus `node_modules` inside git worktrees whose branch is gone or that were left untouched;
- **shows size per tool and its weekly growth**, from snapshots it keeps locally;
- **warns when any file or folder grows fast** (default: more than 1 GB a day), including
  everything under `~/Library/Logs`, `/tmp` and Homebrew's log folders;
- **cleans up safely**: only items from rules marked safe, only the ones you tick, and only by
  moving them to the Trash.

<p><img src="docs/menu.png" alt="Menu (light)" width="380"> <img src="docs/menu-dark.png" alt="Menu (dark)" width="380"></p>

## What it never does

- **No network access.** No telemetry, no analytics, no update checks. Nothing leaves your Mac.
- **No permanent deletes.** Cleanup moves items to the Trash (`FileManager.trashItem`); you can
  put them back from Finder. Empty the Trash yourself when you are sure.
- **Nothing without your confirmation.** Scanning is read-only. Cleanup is a dry run unless you
  name each item, and every item is checked again (still exists, still inside your home and its
  rule folder, rule still marked safe) right before it moves.
- **No guessing on user data.** Session transcripts, chat history, worktrees and simulator
  devices are shown but never offered for cleanup; use the tool's own command for those.

## Install and run

Requires macOS 14 or later and Xcode (Swift 6 toolchain).

```sh
git clone <this repository> agentsweep && cd agentsweep
swift build -c release

# Command line
swift run -c release agentsweep scan          # sizes per tool, weekly growth, top items
swift run -c release agentsweep growth        # per-tool change over a day and a week
swift run -c release agentsweep alerts        # fast-growth alerts
swift run -c release agentsweep clean         # dry run: lists safe items with ids
swift run -c release agentsweep clean --confirm 434319095c,23caf04ad6   # move those to the Trash
swift run -c release agentsweep rules         # list the rules

# Menu-bar app (a real .app bundle is needed for notifications)
scripts/build-app.sh
open build/AgentSweep.app
```

The app scans when it starts and every 6 hours while it runs. **Scan now** rescans; **Review
cleanup** opens a list of the safe items, largest first, with one checkbox each (none ticked by
default, plus **Select all safe** / **Select none**); it shows how much the selection frees, asks
once more before moving anything to the Trash, and then reports what moved, with **Open Trash**.
Each fast-growth alert has **Show in Finder** and **Ignore this path**; ignored paths (and
everything inside them) no longer alert, are listed under **Ignored (n)** with **Stop ignoring**,
and are never touched on disk.

![Review cleanup](docs/cleanup.png)

For a full picture, give the app (or Terminal, for the CLI) **Full Disk Access** in System
Settings → Privacy & Security. Without it some folders are reported as unreadable and skipped;
the scan still finishes.

Snapshots live in `~/Library/Application Support/AgentSweep` (`history.json`,
`nodes-latest.json`, `alerts.json`, `ignored.json`).

### Try it on a fake home

```sh
Tests/Fixtures/make_fake_home.sh --check     # builds a temp home, scans it, compares with du -sk
swift run agentsweep scan --home /path/printed/above
AGENTSWEEP_HOME=/path/printed/above open build/AgentSweep.app   # or run the binary directly
```

With `--home` (or `AGENTSWEEP_HOME`) pointing at a folder other than your home, absolute
watch folders such as `/tmp` are skipped, snapshots are stored inside that folder, and cleanup
moves items to `<that folder>/.Trash` instead of your Trash.

## How sizes are counted

Like `du -sk`: allocated blocks, symbolic links not followed, each hard-linked file counted once,
folders nested inside another scanned folder counted once in the total. Unreadable folders are
reported, not fatal. Roots are scanned in parallel.

## Adding a rule

All locations live in one data file:
[`Sources/AgentSweepCore/Rules/agents.json`](Sources/AgentSweepCore/Rules/agents.json).
Adding a tool needs no code change:

```json
{
  "id": "mytool.cache",
  "tool": "My Tool",
  "kind": "cache",
  "paths": ["~/Library/Caches/com.example.mytool", "~/.mytool/logs"],
  "safety": "safe",
  "cleanup": "children",
  "minAgeDays": 7,
  "source": "docs: https://example.com/mytool/storage (accessed YYYY-MM-DD)",
  "note": "Rebuilt on next launch."
}
```

| Field | Meaning |
|---|---|
| `paths` | Relative to home, starting with `~/`. `*`, `?` and `[...]` work within one path component. |
| `kind` | `logs`, `cache`, `sessions`, `worktrees`, `build` or `simulator`. |
| `safety` | `safe`: regenerated by the tool, offered for cleanup. `review`: may hold user data, shown only. `never`: shown only. |
| `cleanup` | `path` (default): the whole folder is one item. `children`: each entry inside is one item. |
| `minAgeDays` | With `children`: only offer entries not modified for this many days. |
| `source` | **Required.** Where the path comes from: a docs URL with access date, or "observed default" / "unconfirmed". |

`watchRoots` lists extra folders checked only for fast growth. `worktreeDiscovery` lists folders
searched for linked git worktrees; their `node_modules` is offered when the worktree's branch is
gone, the repository no longer knows the worktree, or nothing in it changed for `staleDays`.
AgentSweep reads git metadata files directly and never runs git. When in doubt, mark a rule
`review`, and run `swift test` after editing the file.

## Project layout

- `AgentSweepCore`: scanning, rules, snapshots, growth alerts, cleanup planning (no UI).
- `agentsweep`: the CLI.
- `AgentSweepApp`: the SwiftUI menu-bar app.
- `Tests`: every test builds its own temporary fake home; the real home is never touched.

## Türkçe

AgentSweep, yapay zekâ kodlama ajanlarının (Claude Code, Codex, Cursor, Gemini/Antigravity,
Orca…) Mac'te bıraktığı dosyaları izleyen bir menü çubuğu uygulaması ve komut satırı aracıdır.
Her aracın kapladığı alanı ve haftalık büyümesini gösterir; günde 1 GB'tan hızlı büyüyen bir
dosya ya da klasör görürse uyarır.

- **İnternete hiç bağlanmaz**; telemetri yoktur.
- **Hiçbir şeyi kalıcı silmez**: temizlik yalnızca "güvenli" işaretli kurallardaki, sizin tek tek
  işaretlediğiniz öğeleri Çöp Sepeti'ne taşır. Finder'dan geri alabilirsiniz.
- Oturum kayıtları, sohbet geçmişi, worktree'ler ve simülatör cihazları gösterilir ama temizliğe
  önerilmez.
- Bir uyarıyı **Ignore this path** ile susturabilirsiniz; dosyaya dokunulmaz, **Ignored (n)**
  listesinden **Stop ignoring** ile geri alınır.

Yeni bir araç eklemek için `Sources/AgentSweepCore/Rules/agents.json` dosyasına bir kural
eklemeniz yeterli (yukarıdaki "Adding a rule" bölümü).

## License

MIT. See [LICENSE](LICENSE).
