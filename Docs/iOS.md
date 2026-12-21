# The iOS app

`HeftiOS` and its two extensions, as they differ from the Mac. The live
surface itself is shared and described in `EditingSurface.md`; this is what
sits around it on a phone.

## Building and seeing it

```bash
xcodebuild -scheme HeftiOS -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme HeftiOS -destination 'generic/platform=iOS' -allowProvisioningUpdates build
xcrun devicectl device install app --device <udid> <path>/HeftiOS.app
```

`HeftiOSUITests` taps the simulator for real, through XCUITest, on a
throwaway vault, and reads the saved file back; it covers the properties
table, and runs with
`xcodebuild test -scheme HeftiOSUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`.
Nothing else can tap the simulator from a script, so DEBUG builds read launch
variables (`SIMCTL_CHILD_` prefixed for `simctl launch`) that set a screen
up for a screenshot: `HEFT_IOS_VAULT` opens a folder without the picker,
`HEFT_IOS_TAB`, `HEFT_IOS_NOTE`, `HEFT_IOS_DAY`, `HEFT_IOS_FOLDED` place the
view, `HEFT_IOS_SCROLL_TO=<path>` scrolls Recent to a note, `HEFT_IOS_CARET` and `HEFT_IOS_SELECT` give the editor the keyboard,
`HEFT_IOS_TYPE` types through the delegate as the keyboard does, `HEFT_IOS_TYPE_AFTER=<s>` once the keyboard has been up that long (`⏎` is
Return), `HEFT_IOS_PASTE` inserts its text at once as a paste does, `HEFT_IOS_ACTIONS` runs editor actions by name, and `HEFT_IOS_NEW`
opens New Note with a name (`HEFT_IOS_NEW_KIND=folder` switches it to a folder, `HEFT_IOS_NEW_CONFIRM`
also creates it), `HEFT_IOS_SETTINGS` opens Settings on a page (`root`,
`appearance`, `vault`), `HEFT_IOS_ITEM_ACTION=rename|move|delete:<path>`
asks for one in Files (`HEFT_IOS_ROW_DELETE=<path>` asks a row's own delete question), and `HEFT_IOS_RUN` carries one out after the first
scan (`rename:<path>:<name>`, `move:<path>:<folder>`, `delete:<path>`, `duplicate:<path>`). `HEFT_IOS_OPEN=<path>` opens a note the
way the Open Note intent does, and several, comma-separated, one after another. `HEFT_IOS_OPEN_FILE=<path>` hands over a file as Files does. `HEFT_IOS_CAPTURE=<text>` opens Capture with it (lines ending in a newline are filed, `HEFT_IOS_QUICK` makes it the full-screen panel), `HEFT_IOS_CAPTURE_SWITCH` turns to the other destination after opening, and `HEFT_IOS_CAPTURE_DRAG=<0…1>` holds the switch's highlight where a drag would. `HEFT_IOS_SHARE=<text>` (with `HEFT_IOS_SHARE_URL`, `HEFT_IOS_SHARE_CHOICE`) opens the share sheet's view inside the app, which compiles it too. `HEFT_IOS_PULL=<points>` pulls a list down that far, title and all, as a finger holding it would. `HEFT_IOS_RESCAN_AFTER=<s>` rescans once that long after opening, with Recent on screen, as a change from another device does. `HEFT_IOS_SCAN_DELAY=<s>` holds every scan back that long, as a large vault in iCloud does. `HEFT_IOS_NOTE_ACTION=delete` deletes the open
note from its own menu, right after `HEFT_IOS_TYPE`'s typing. `HEFT_IOS_CHOOSE=<path>` takes a
folder as the picker does, bookmark included, for a later plain launch to reopen, and
`HEFT_IOS_INTENT_CAPTURE=<text>` files two lines to the inbox through that bookmark. `HEFT_IOS_SEARCH_TAG=<tag>` opens Search in a tag's scope, and
`HEFT_IOS_TAG=<tag>` pushes a tag's list over the note, as a tapped tag does. `HEFT_IOS_REVIEW=<path>` opens the review of that note's agent proposal, and `HEFT_IOS_REVIEW_ANSWER` answers it (`accept:<hunk>`, `reject:<hunk>`, `all`, `apply`). `HEFT_IOS_PENCIL_PALETTE=x,y` opens the format palette as a Pencil squeeze at that point would, and `HEFT_IOS_OUTLINE` opens the note's Outline, and `jump:<n>`
goes to its nth heading. Point them at
a copy of a vault: the editor saves.

## iPad

At full width the iPad has the Mac's layout, `PadRootView`: a sidebar with
the Files, Recent and Tags pill, search and the month at its foot, and the
note beside it. Narrowed in Split View or Slide Over it has the phone's
tabs; so does an iPhone in landscape. The sidebar reuses the phone's lists:
their rows are `NavigationLink(value:)`, which in a `List(selection:)`
select instead of pushing. `HEFT_IOS_PAD_SIDEBAR` shows the sidebar in portrait, `HEFT_IOS_PAD_MODE` picks the pill's mode, and
`HEFT_IOS_PAD_MONTH` opens the month, `HEFT_IOS_PAD_NO_CALENDAR=1|0` hides or shows it (kept by the scene), `HEFT_IOS_PROPERTIES_AS_TEXT=1|0` and `HEFT_IOS_PROPERTIES_FOLDED=1|0` set Show as Text and Start Folded for one launch, `HEFT_IOS_PAD_FORMAT` the Aa popover. `HEFT_IOS_PAD_STEPS=A.md,B.md,back` opens
notes and goes back or forward, a step a second.
The iPadOS menu bar has the Mac's File, Format and View items with the
Mac's shortcuts (`HeftMenuCommands`), acting on the focused window's note
and sidebar through focused scene values.
On a wide iPad the editor's tools are in the note's bar, and the strip
above the keyboard shows only while it has suggestions: with a hardware
keyboard it spanned the whole window, sidebar included.

## Search

The Search tab and the iPad sidebar's search are the Mac's ⌘T bar,
`UniversalSearchList`, assembled from the core's pieces: `BarScope` for
the scopes and their prefixes, `CommandMatch` and `scoredSearch` ranking
commands, tags, folders and notes on one scale, the standard start list
before anything is typed, and text only once names found fewer than ten.
Ask is left out; its agent runs on the Mac. On the iPad it is a panel over
the window, `SearchPanel`, as ⌘T is on the Mac: in the sidebar it read as
part of Files, Recent and Tags. On the phone the scope chips are a bar
under the title; above the keyboard the tab's floating field covered them. Commands are iOS's own,
`MobileCommand`, over the window's `LibraryActions`.

## The vault

The Files picker hands over a security-scoped folder, kept as a bookmark in
the App Group `group.dev.josteng.Heft`. The share extension can read
the bookmark but iOS does not let it use it, so a share it cannot file is
queued there and the app files it on its next scan. The app also publishes a
note list there after every scan, which is both the share sheet's note
search and what the app shows at launch before its own scan lands.

The colours travel in the vault too, in `.heft/appearance.json` beside the
pins: the phone has no colours of its own, and the Mac adopts the file when
it reads a vault and writes it when its Appearance settings change. A vault
the Mac opens with default colours gets no file.

Renaming and moving go through `VaultRename`, so links follow as they do
on the Mac. Deleting tries the system Trash, which for iCloud Drive is the
Files app's Recently Deleted, and falls back to the vault's `.trash`, where
Obsidian keeps what it deletes.

A photo or file added from the keyboard strip goes where the Mac's standard
attachment plan puts it, named as the Mac names a pasted picture, and is
embedded on a line of its own after the caret's line.

Notes are donated to Spotlight after a scan that changed the tree, as
`NoteEntity`s; a tap on one runs `MobileOpenNoteIntent`, which is also the
Shortcuts and Siri action. The entity query finds the vault through
`NoteEntityQuery.vaultLocator`, which the app points at its bookmark.

A Markdown file opened from Files or a share sheet is opened in place,
never copied: one inside the vault opens as its note, and one outside is
refused with an alert, since Heft edits only the vault it shows.

The Today widget cannot open the vault either: the app writes
`TodaySnapshot` to the App Group after each scan and save, and the widget
draws that. `heft://today` and `heft://open?path=` open the calendar or a
note.

There is no FSEvents on iOS. The app rescans on launch, on returning to the
foreground, after its own writes, and when `VaultWatcher` hears of a change
from another device, starting from the Mac's `IndexCache` so a scan reads
only what changed. The watcher presents the vault folder, which iCloud's
writes notify; a Spotlight metadata query sees nothing in a vault inside
another app's iCloud folder, so it is not used.

## Saving

A note saves a second after typing stops and when it is left. A save is
written only over the text it was based on, because the Mac autosaves and
iCloud delivers that late. A file that changed meanwhile on other lines,
as a capture does, is merged with `NoteMerge` and the editor takes the
result as it takes a reload; one changed on the same lines, renamed or
deleted, stops saving and offers Use Theirs or Keep Mine. Typing that cannot
be saved is kept as a `DraftStore` draft, as on the Mac, and a draft still
there when the note next opens becomes a recovery note beside it. The
loading and saving are `NoteSync` in `HeftCore`, so their ordering is tested
on the Mac.

## Agent proposals

Proposals are the files the Mac's `heft propose` writes into
`.heft/proposals/`, which iCloud brings over like notes, so review on the
phone needs no store or sync of its own. `MobileReview` reads them on every
scan and asks iCloud for any still a placeholder; the review itself is the
Mac's, shared (`Docs/Proposals.md`). Typing in the note is saved before a
review opens, since the hunks are measured against the file, and an
accepted change is written through a coordinator and reaches an open note
by its usual reload. Versions of a note iCloud set aside join the same list,
collected after each scan. The banner floats over the note, which runs under the
bar, so the editor's top inset grows by its height.

## Handoff

The open note is offered as `HandoffNote`: its vault-relative path and the
vault folder's name, since the two apps reach the same vault by different
paths. It needs both apps signed by the same team, and the iPhone reads
the Mac app's team from its entitlements, which on macOS need a profile:
`bundle.sh` signs with a development profile and `Config/Heft.entitlements`
when a team is set. Releases carry neither, so a released Mac app hands off
to the phone but not back. The Mac makes the activity current itself
instead of setting `window.userActivity`, which Siri's pointer uses.

## Gotchas

- `.inspector` goes on the split view, outside every navigation stack. On
  a note pushed onto the phone's stack it stopped the stack pushing; on
  the iPad's note it froze the note and the panel; on the note pane's
  stack, in landscape, hiding the sidebar left the note its old width.
  The panel learns the open note from `PanelNoteKey`.
- The appearance makes its dynamic colours afresh on every read, and
  `UIColor` compares those by identity: compare them resolved, light and
  dark, or every SwiftUI update restyles the note, which closes any menu
  that just opened over it.
- Restyle after a caret move or focus on the next run-loop pass, never
  inside the delegate callback: rewriting attributes while UIKit places a
  tap's caret makes it drop the tap, and the caret lands at the end.
- A range selection keeps the caret's reveal. Revealing the lines under a
  dragged handle changed their height mid-drag, and the text view scrolled
  to chase the handle.
- The calendar folds on the reader's own scrolling only. Folding resizes
  the note, which moves its scroll offset, and reacting to that made the
  two flicker against each other.
- The folded calendar's strip replaces the grid when the fold animation
  completes, not on a timer: the spring settles past its nominal duration.
- A selection made as the keyboard rises arrives before the keyboard strip
  has a width; measure it after layout or it scrolls nowhere.
- `calendar.day` and other new SF Symbols draw nothing on older systems;
  check `UIImage(systemName:)` and fall back.
- A `UIToolbar` as the keyboard accessory moves what does not fit into a
  "…" menu; the strip is a scroll view in a glass capsule for that reason.
