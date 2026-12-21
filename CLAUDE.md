# Heft

Native macOS markdown vault editor (Bear/Obsidian alternative). Pure Swift with a
native Xcode app target and a SwiftPM core package, targeting macOS 26. Sync is just
pointing the vault folder at iCloud Drive; there is no custom sync engine. Opens an
existing Obsidian vault unmodified, including its `.obsidian/` config.

```bash
Scripts/smoke.sh                                # does the app actually start?
Scripts/run.sh [vault] [note]                   # Xcode build, then launch
Scripts/run.sh --sandbox [vault]                # ...with isolated preferences
Scripts/bundle.sh debug                         # Xcode build without launching
Scripts/install.sh [--install-only]             # release install; launches by default
swift test                                      # core, live-surface, and disposable-vault checks
swift run Heft stats <vault>                    # read-only index report; safe on the real vault
swift run Heft render <vault> <note> [caret]    # what the live surface would draw, headless
swift run Heft daily <vault> [YYYY-MM-DD]       # template expansion without the GUI
swift run Heft help [--json]                    # every verb and flag, from CommandLineSpec
swift run Heft version                          # also --version and -v
xcodebuild -scheme HeftiOS -destination 'generic/platform=iOS Simulator' build   # the iOS app
xcodebuild test -scheme HeftiOSUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'   # real taps
    # DEBUG launch variables set up a screenshot; Docs/iOS.md lists them
swift run Heft proposals <vault>                # agent edits waiting for review
swift run Heft conflicts <vault> [note]         # lines iCloud set aside; --propose files them for review
swift run Heft backlinks|links|outline <vault> <note>   # the resolved link index
swift run Heft tags|config <vault>              # tags with counts; settings as JSON
swift run Heft find <vault> <query>             # --files for notes not lines, --limit N
swift run Heft search <vault> <query>           # names ranked as ⌘T ranks them
swift run Heft files <vault> --sort recent      # also used, edited, name
swift run Heft chats <vault> [query]            # past Ask chats; --read <id>
swift run Heft spell <vault> [note]             # misspellings and grammar; --no-grammar, --json
swift run Heft read <vault> <note>              # --lines N-M reads a part, and records no read
swift run Heft capture <vault> "text"           # one line to the inbox; --daily, --to <note>, --done, --at <ISO time>
swift run Heft export <vault> <note> <out.pdf>  # rendered note as a PDF, headless
    # --force is needed when the output file already exists
    # --text-size N --paper a4|letter|legal|tabloid --landscape --margin narrow|normal|wide --title
    # --palette vivid|muted --heading-font system|new-york
swift run Heft rename <vault> <path> <new> --now   # writes unreviewed; --dry-run first
Scripts/perf.sh <vault>                         # what a keystroke, a publish, idle and a save cost; copies the vault
TEST_RUNNER_HEFT_PROBE_BUNDLE=<id> xcodebuild test -scheme HeftIntentTests   # what Siri sees on screen; see the test header
Scripts/release.sh [--version X] [--notarize]   # signed, notarised zip plus the Homebrew cask, in dist/
Scripts/publish.sh [--version X]                # the GitHub workflow end to end: run, approve, notes, publish, tap
```

## Architecture

Five targets:

- `HeftCore`: pure logic. Never imports AppKit or SwiftUI. Parsing, the link index,
  the vault scanner, moment.js date formatting, live-mode decorations, the file
  watcher, the draft mirror, the frecency ranking, and the agent CLI. It builds
  for iOS too; the few macOS-only parts (FSEvents, Obsidian's vault registry,
  finding `claude`) are fenced with `#if os(macOS)`.
- `HeftVimCore`: Foundation-only modal editing grammar. It returns edits and
  selections but never owns an editor buffer or imports AppKit. Anything it
  cannot answer from the text alone — which lines are on screen for `H M L`,
  replaying a macro's keys against a document it does not hold — comes back as
  a `VimHostAction` for the text view to carry out.
- `Heft`: the macOS shell. SwiftUI chrome around an `NSTextView`.
- `HeftCapture`: the App Intents extension. The two Spotlight captures run
  here, in a sandboxed process of their own, so that filing a line never
  launches or activates the app. Foundation and `HeftCore` only.
- `HeftTextKit` (a folder, not a module): the live surface's styling and
  drawing, `LiveStyler`, `LiveWidgets`, `Theme`, compiled into both the Mac
  app and the iOS app. It is written against AppKit's names; on iOS
  `PlatformText.swift` maps them to UIKit, and only what has no counterpart
  of the same shape is branched with `#if os(macOS)`.
- `HeftReview` (a folder too): reviewing agent proposals, the decisions in
  `ProposalReviewing` and the banner, sheets and rows, compiled into both
  apps. Each app wraps the views in a few lines over its own model.
- `HeftiOS`: the iPhone and iPad companion. Browse, read, search, the daily
  calendar, and capture, over `HeftCore`. Notes open in the live surface,
  `LiveNoteEditor`: a `UITextView` on TextKit 2 styled and drawn by
  `HeftTextKit`, saving as it goes, and refusing a save over a file changed
  elsewhere until the reader picks a version. The vault is a
  bookmark from the Files picker, and there is no watcher: it rescans.
  Two iOS extensions ride along: `HeftControls` (Control Center, Lock Screen
  and Action button capture) and `HeftShare` (the share sheet). The bookmark
  sits in an App Group so the share extension can reach the vault; a share
  that still cannot is queued there and filed by the app.

The dependencies are Apple's swift-markdown (cmark-gfm), SwiftMath (LaTeX), and
swift-markdown-engine for its syntax-highlighting grammars.

Vault-wide scanning, indexing, settings, recents, and file watching live in a
shared `VaultSession`. Each window owns a separate `AppModel` for its open note,
navigation, folder focus, and visible panels. A focused folder scopes browsing
and search without turning that folder into another vault; multiple windows can
therefore show different parts of one vault without duplicate watchers or indexes.

## Rules

Break one of these and something goes quietly wrong rather than failing.

- **`HeftCore`, `HeftVimCore` and `HeftCapture` never import AppKit or
  SwiftUI.** That boundary is what lets the whole command line run without a
  window, and it is enforced by the fact that they do not link them.
- **A capture intent lives in `HeftCapture` and nowhere else.** A background
  intent declared in the app runs *in* the app, and macOS activates the app to
  run it; one declared in both is run by whichever is already running, which
  is the app. A test fails on a copy in the app target.
- **The buffer *is* the file.** Markup is hidden by collapsing it — the
  characters keep their place in every offset and get a hairline font — so the
  text storage always equals the file byte for byte. Nothing is ever rewritten
  to make it render. Anything that would need rewriting is not a feature Heft
  can have; a line-break setting was removed for exactly this.
- **Never point the GUI at the real vault while testing. It autosaves.** Use
  `Scripts/run.sh --sandbox` with a disposable copy, or the read-only `stats`
  and `render` verbs. Without `--sandbox` a test launch also repoints where
  Spotlight capture files things.
- **Everything reads and writes preferences through `HeftDefaults.shared`,**
  never `UserDefaults.standard`, or `--sandbox` leaks. A test fails if any call
  site reaches for the latter.
- **`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`** is needed for
  `xcodebuild`, `actool` and `swift test` wherever `xcode-select` points at the
  Command Line Tools. `Scripts/bundle.sh` sets it for itself.
- **`log` is a zsh builtin, so `log show` prints nothing.** The unified log
  is `/usr/bin/log show`; filter `runningboardd` out or it floods the dump.
- **Launch the app detached** (`nohup … >/dev/null 2>&1 &` then `disown`), or a
  backgrounded GUI app holds the shell's stdout open and the caller blocks
  until it quits.
- **Every assertion is proven to fail under a deliberate defect.** A test that
  cannot be made to fail is not tested; several here passed by luck until they
  were mutated.
- **Three verbs write without going through review, and each asks for it.**
  `rename` needs `--now`, `export` refuses an output path that is already
  taken unless `--force`, and `capture` only ever adds a line to a note
  inside the vault. `daily` creates today's note and cannot overwrite one.
  Everything else that changes a line already written is a proposal.
- **Check drawing by drawing.** `heft export` writes a note to PDF headlessly
  and `heft render` reports what the surface would draw, so a claim about a
  table or a formula can be looked at. `ImageRenderer` sees layout and custom
  drawing but not AppKit-backed controls; nothing in the suite reaches a real
  toolbar or a cursor.

## Where the rest is

`CLAUDE.md` is read on every request, so it holds what is always true. The
reasoning behind each area lives beside it and is worth reading *before*
changing that area, because most of it is a record of what was tried and did
not work:

| Read | Before touching |
| --- | --- |
| [`Docs/EditingSurface.md`](Docs/EditingSurface.md) | `LiveDecorator`, `RestyleScope`, `LiveStyler`, `LiveWidgets`, typing, tables |
| [`Docs/WindowsAndSettings.md`](Docs/WindowsAndSettings.md) | `AppModel`, the sidebar, any settings pane, renaming, startup |
| [`Docs/Proposals.md`](Docs/Proposals.md) | `AgentCLI`, `ProposalStore`, the review centre, `CommandLineSpec` |
| [`Docs/Gotchas.md`](Docs/Gotchas.md) | AppKit, TextKit, printing, preferences, the icon — and when something behaves impossibly |
| [`Docs/VimMode.md`](Docs/VimMode.md) | `HeftVimCore` |
| [`Docs/AgentIntegration.md`](Docs/AgentIntegration.md) | the agent-facing surface, as a user sees it |
| [`Docs/iOS.md`](Docs/iOS.md) | `HeftiOS`, `HeftShare`, `HeftControls`, the vault bookmark, saving on iOS |

`Docs/Gotchas.md` also carries the **known gaps**: what is deliberately not
finished, so a rough edge is not mistaken for a regression.

**What goes where, so the docs stop growing by a paragraph per fix.** The
comment beside the rule in the code is the primary record and the only place
a fact has to be. A Docs paragraph is for reasoning that spans files or a
rejected approach a reader would otherwise retry; it states the rule and the
one reason, not the story of finding it. A Gotchas bullet is under five
lines. Measurements go in the commit message, test names stay in the tests,
and a fix that replaces a rule replaces its paragraph rather than adding one.

## The icon

`Resources/Heft.icon` is a layered macOS 26 icon, compiled by `actool` during
bundling into `Assets.car` plus an `.icns` fallback. Its format is undocumented
and was reverse engineered; see `Resources/Heft.icon/README.md` before editing.

## Decisions already made

Kotlin Multiplatform was evaluated and rejected: the only portable slice is the
parser and link index, which is not worth the Gradle/SKIE boundary, and iOS is the
next target and is Swift anyway. The Gradle, JDK, XcodeGen and KMP-framework
pre-build phase a shared module needs cost more than the slice is worth.

A web-based renderer was rejected outright. This is a native app.

Embedding real Neovim was the earlier plan for Vim mode and was reversed: an
embedded editor wants to own its own buffer, and TextKit 2 being the single
buffer is what this app is built around. `HeftVimCore` is an original
Foundation-only state machine instead. `Docs/VimMode.md` has the rest,
including the test oracle and the licensing boundary.
