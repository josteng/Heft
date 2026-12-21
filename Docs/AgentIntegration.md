# Agent integration

Heft is a CLI before it is a window: `Main.swift` dispatches headless verbs and
only calls `HeftApp.main()` when none of them match. The agent integration is
more verbs on that same entry point — no daemon, no port, no second binary.

The point of it is that **an agent does not edit your notes**. It proposes, and
Heft asks you. An agent writing straight into the vault is indistinguishable
from your own typing an hour later, and there is nothing left to review.

## The verbs

`heft` below is the built binary: `.build/debug/Heft`, or
`/Applications/Heft.app/Contents/MacOS/Heft` once installed.

**`heft help --json` is the list**, and the only one: it is generated from
`CommandLineSpec`, which is also what the installed `heft` wrapper is built
from. What follows is the part of it this document is about, and it will be a
subset — read the real list rather than trusting this one to have kept up.

The folder name in a window's title bar drags out as that window's root, so
its path can be dropped straight into an agent's prompt or a terminal.

```bash
heft find <vault> <query>              # full-text search, path:line: preview
    --files                            # ...which notes matched, and how often
    --limit N                          # ...more than the first 40 lines
heft read <vault> <note>               # a note's source, by name or by path
    --lines N-M                        # ...only that range; records no read
heft spell <vault> [note]              # what the editor underlines, and why
    --no-grammar                       # ...spelling only, without the blue
    --limit N                          # ...stop after N; the whole vault is a lot
heft files <vault>                     # every file, attachments included
    --notes                            # ...Markdown only
    --sort used|recent|edited|name     # ...the search bar's orders; recent is
                                       #    what the reader last opened in Heft
    --by-use                           # ...as --sort used
    --by-agent                         # ...what an agent has already proposed to
heft search <vault> <query>            # notes, folders and tags by name, ranked
    --kinds notes,folders,tags         #    as ⌘T ranks them; text is `find`
heft chats <vault> [query]             # past Ask chats, latest first
    --read <id>                        # ...one of them in full

heft capture <vault> "text"            # add one timestamped line to the inbox
    --daily                            # ...to today's log marker instead
    --to <note>                        # ...to that note, inside the vault
    --done                             # ...as a ticked task, `- [x] 14:32 text`
    --at 2026-03-04T09:15:00+01:00     # ...stamped then, and filed where it would
                                       #    have gone then: under that day in the
                                       #    inbox, or with --daily in that day's
                                       #    note, in time order among its lines
    -- "--text"                        # ...after a lone --, text; any flag it does
                                       #    not know is refused, and nothing written

heft propose <vault> <note.md> \       # the new body arrives on stdin
    --summary "what this is for" \
    --agent claude-code
heft propose <vault> <note.md> --from /tmp/new-body.md
heft propose <vault> <note.md> --replace   # anchored old/new pairs instead

heft propose <vault> <path> --delete    # propose removing it; reads no body
heft propose <vault> <path> --move <to> # propose moving it, repointing links
heft propose <vault> <note> --group "…" # join several into one change
heft propose <vault> <note> --replacing <id>   # take a pending one's place

heft changes <vault> <note>            # what moved since you last read it
heft proposals <vault>                 # what is waiting for review
heft conflicts <vault> [note]          # lines iCloud set aside; --propose files them
heft diff <vault> <proposal-id>        # what one of them would change
heft drop <vault> <proposal-id>        # withdraw one, naming who left it
```

`--json` on `find`, `files`, `outline`, `links`, `backlinks`, `spell` and
`tags`: a
note's path can hold a quote or a colon, and the column form cannot say which.
`find` says how many matching lines it withheld rather than stopping silently.

`spell` reports what the editor would underline and nothing else: code,
math, frontmatter, tags, link destinations and footnote labels are skipped, so
a proofreading pass does not spend its findings on `thatIsNotAWord`. Each line
is `path:line:column`, then `spelling` or `grammar`, then the word and its
corrections or the clause and what is wrong with it. The suggestion is macOS's
own, so acting on one is a `propose` like any other edit.

An id is a name, taken from the `--summary`: `tighten-the-opening`, and
`tighten-the-opening-2` for the next one like it. It was a bare UUID, which
nobody can read, say out loud or type, and which a review listing would have
shown as a column of hex. A proposal with no summary is named after its note.

`heft diff` takes any prefix long enough to name one proposal. **`heft drop`
takes the whole id**, because it cannot be undone: a prefix names a different
set of proposals at different times, so one that is unique today deletes
something else next week without ever being reported as ambiguous. Reading the
wrong proposal costs nothing; dropping it costs the work.

**One note holds one pending proposal.** A second is refused, naming the one in
the way. Both would be diffed against the note *as it is now*, so accepting
either leaves the other asking for a note it was never rebased onto, and its
hunks read as an attempt to undo what was just accepted.

There is no amend verb, deliberately: an id is a name, and a name that quietly
comes to mean something else makes the review list lie about what it is asking.
A changed proposal is a new proposal, and `--replacing` is the drop and the
propose in one command. It stores the new one first and drops the old one
after, so a failed write leaves the old proposal standing rather than neither,
and re-proposing under the same summary keeps the same name rather than
numbering it.

An empty string is refused outright — it is a prefix of every id, and
`heft drop "$ID"` from a shell that expanded `$ID` to nothing used to delete
whichever proposal happened to be first, and report success.

`heft rename <vault> <path> <new>` writes without review, so it needs `--now`
to say you meant it. `--dry-run` says what it would do and does nothing, which
is the right thing to show somebody first. `propose --move` is the same change
asked for rather than made, and is what to reach for when nobody is watching
the terminal.

`heft export` is the other one that writes outside the review path, and the
only verb whose target is an arbitrary path outside the vault. It refuses a
path that is already taken unless `--force`.

### Kinds, and changes that span notes

A proposal used to be one note's new body, and two things ran that out. A
proposal for a note that **does not exist** had no note to draw a banner above,
so it could not be reached from the app at all. And a change across twelve
notes was twelve unrelated proposals: accepting seven left the vault
half-changed with nothing recording that they belonged together.

So a proposal carries a **kind** — edit, create, delete, move — and an optional
**group**. A group's id is the slug of its summary, which is why an agent joins
one by repeating the same words rather than by passing an id around. A group of
one is not a group.

Deleting and moving read no body: there is nothing to accept part of, so they
are answered whole. Accepting a group applies its edits first and its moves and
deletes afterwards, because a move renames the file the edits were written
against. It is deliberately **not atomic**: refusing to apply eleven changes
because the twelfth is stale is worse than applying eleven, and what is left
unanswered stays in the list as a smaller change — the same rule a
part-reviewed proposal already followed.

Also read-only, and better than `grep` at every one of these:
`heft outline` for a note's headings, `heft links` and `heft backlinks` for the
resolved link graph, `heft tags`, and `heft config` for the vault's settings as
JSON.

`heft attachment <vault> <note> [filename]` answers the one question `config`
cannot. Where an attachment goes is a list of rules tried in order — what
`.obsidian/app.json` says, what the notes near this one already do, the nearest
folder of a given name, beside the note, a fixed folder — because a real vault
keeps files in several places under several names, and one configured folder
name would be wrong in most of them. This resolves them the way a paste in the
editor does and prints the folder, the rule that answered, and the link text to
write. It does not copy anything: moving files into a vault is the caller's,
and a verb that did it would be the thing proposals exist to prevent.

`propose` takes the **whole new body of the note**, not a patch. An agent
already has the finished text in hand, and a full body cannot fail to apply.
Heft works out the hunks itself. Where restating a long note to change a
paragraph is silly, `--replace` takes anchored `old`/`new` pairs and refuses an
anchor that matches more than once, so a bad anchor fails at the command rather
than at review time.

### Read it before you replace it

Replacing a note wholesale is only safe if the agent saw the note it is
replacing. `heft read` records what it handed over, and a whole-body `propose`
is **refused** both for a note that has changed since and for one that was
never read at all. Without the first, a line typed between the read and the
proposal came back as an ordinary removal among the agent's own hunks. Without
the second, every line of the note was unseen and nothing said so. A note that
does not exist yet, or one that is empty, has nothing to lose and needs no
read; nor does `--lines`, which reads a part and records nothing.

`heft changes <vault> <note>` is the way out — it diffs the recorded read
against the file as it is now — and then the note is read again. `--replace` is
exempt, because its anchors are resolved against the current note and fail if
the text they named has moved, which is the stricter check.

The record is one snapshot per note, in Application Support rather than in the
vault: it is one machine's scratch state, and writing a file into an iCloud
vault on every read would sync for nobody's benefit. `HEFT_READ_LOG` moves it.

## What happens in the editor

A proposal is a JSON file under `<vault>/.heft/proposals/`. The vault watcher
already sees that folder, so the app notices within its usual coalescing
latency — no polling, no extra watcher.

- **The review centre** sits at the top of the sidebar and lists everything
  waiting: groups, single edits, and structural changes. It is the only place
  that can show a change with no note behind it.
- A banner still appears above the note a proposal is about: the summary, the
  agent, `+n −m in k places`, and Review / Discard. Seeing a diff where you are
  reading it is the part that already worked, and centralising it would have
  been a downgrade.
- **One banner per note, ever.** A change that belongs to a group says so on
  that banner and points at the centre, rather than a second banner stacking on
  the first. A delete or a move never appears in a banner at all: a bar over the
  page offering to delete the page is the wrong place to decide that.
- **Review** opens the hunks, each with its own Accept and Reject.
- Accepting one hunk applies it and rewrites the proposal to hold only what is
  still undecided. Rejecting one removes it from the proposal for good. So a
  half-reviewed proposal is a smaller proposal, never a lost one.
- ⌘P → "Review agent proposals" reaches them from any note.

Two details that matter in practice:

- The diff is computed against the note **as it is now**, not against what the
  agent read. You are deciding about your current note. If it moved on since,
  the banner says so rather than silently rebasing.
- An accepted change to the note you have open goes through the buffer, so it
  joins the normal autosave and undo path instead of racing it.

## Teaching an agent to use it

`heft agent-setup <vault>` writes all of it, and File ▸ Set Up Agent Access is
the same thing from the app. Three files:

- `CLAUDE.md` and `AGENTS.md`, each carrying the same generated section between
  `<!-- heft:agent-guide -->` markers. Two files because Claude Code reads one
  and Codex and most of the rest read the other; the same section in both
  because it is generated, and generated text cannot drift. Everything outside
  the markers is yours, including each file's own preamble, which is why they
  are not copies of one another.
- `.claude/settings.json`, which is what turns "do not write notes directly"
  from a request into a rule. `Edit(**)` is denied, and `Bash(heft:*)` is
  allowed without a prompt.

  One rule, and it has to be spelled `Edit`: Claude Code matches a path-scoped
  rule against the file a tool would touch, and only `Edit(path)` takes part in
  that check, so it covers Write and NotebookEdit too. `Write(**)` and
  `NotebookEdit(**)` are rejected as rules that match nothing, and a settings
  file carrying one is set aside entirely, leaving the vault with no rule at
  all. Heft wrote those two until version 10 of the guide and now removes them
  when it finds them.

  The deny rule carries a path rather than being a bare tool name on purpose:
  the workflow below writes a scratch file in `/tmp` and reads it back with
  `--from`, so denying the tool outright would make the setup that enforces
  the contract the setup that prevents following it. Your own entries in that
  file are merged with, never replaced, and a file that is not valid JSON is
  left alone rather than overwritten.

Codex has no per-project deny list of this kind, so for it the rule lives in
`AGENTS.md` and is followed rather than enforced. Its `[projects."/path"]` table
carries only `trust_level`; permissions live in `~/.codex/config.toml`, which
Heft has no business writing.

Its enforcement is a sandbox rather than a deny list, and neither ready-made
mode is the rule we want. Measured with `codex sandbox`, which runs a command
under the same seatbelt without a model:

| mode | direct edit to a note | `heft propose` |
| --- | --- | --- |
| `read-only` | blocked | **blocked** (cannot create `.heft/proposals`) |
| `workspace-write` | **allowed** | allowed |

A `[permissions.<name>.filesystem]` profile maps absolute paths to `read`,
`write`, `none` or `deny`, and can express the rule exactly: the vault `read`,
its `.heft` folder `write`. It replaces the default access set, so the system
paths have to be granted alongside, and it is selected with `default_permissions`
or `-P`. That is a thing to hand somebody, not a thing to install for them.

Where Codex is *stronger*: its sandbox is enforced by the kernel, so it also
covers the shell. Claude Code's deny rule does not — `Bash` is not denied, so
`sed -i` is not covered by it.

The guide is stamped with a version, because it is copied *into* your vault and
frozen there. Every agent verb checks the stamp and says on stderr when the
vault is behind; the review centre at the top of the sidebar offers the same.
Nothing rewrites these files on its own. A vault with no guide is asked once,
in that same slot while nothing is waiting for review, and Not Now is
remembered for that vault; General settings can switch the question off.

### The guide, by hand

If you would rather not run `agent-setup`, this is the shape of what it writes.
Put it in the `CLAUDE.md` at the root of your vault:

````markdown
# Vault

This is an Obsidian vault, edited in Heft. `heft` is
`/Applications/Heft.app/Contents/MacOS/Heft`.

## Never write notes directly

Do not use Write or Edit on `.md` files in this vault. Propose instead, and I
review in the editor:

```bash
heft read . "Note Name" > /tmp/note.md      # read it
# …produce the complete new body at /tmp/new.md…
heft propose . "Path/To/Note.md" \
    --from /tmp/new.md \
    --summary "one line on what this changes"
```

If `propose` says the note has changed since you read it, run
`heft changes . "Path/To/Note.md"`, then read it again and rebuild on top.

`heft find . <query>` searches the vault, `heft files .` lists every note.
`heft proposals .` and `heft diff . <id>` show what is already waiting.

Say what you proposed and stop. Do not wait for the review, and do not apply
your own proposal.
````

The last paragraph earns its place: without it an agent tends to propose a
change and then "helpfully" write the file as well.

## Asking from the search bar

Ask (⌘6) runs the reader's own `claude -p` headless and reads its
`stream-json`. Heft never calls a model itself: the login stays in Claude
Code, where its terms want it, and a Heft that called the API would need a key
of its own. What Heft decides is what the run may touch, and it decides it
with flags alone (`AgentInvocation`), so nothing in the vault or the reader's
setup can widen it:

- Only Read, Grep, Glob and Bash exist; Bash gets Claude Code's read-only
  commands and the `heft` verbs that read or propose. No setting sources, no
  MCP servers: a vault's `.claude/settings.json` allow rule would otherwise
  reopen what the flags close, so its CLAUDE.md and AGENTS.md are handed over
  as text instead.
- `blockReadsOutsideWorkingDirectories` is set, because the read-only shell
  commands otherwise read anywhere on the disk: a run limited to `Work/`
  printed `../Home/` with `cat` before it was.
- `heft` is told the vault in `HEFT_AGENT_VAULT` and the folder in
  `HEFT_AGENT_SCOPE`, and checks both before any verb runs: only the verbs
  the flags allow, only that vault however it is spelled, and no path,
  `--from` included, that resolves outside the folder once symlinks are
  followed. The run cannot unset them: no allowed command assigns a variable.
- Nothing prompts. A refused read comes back as a denial, and allowing it adds
  its folder with `--add-dir` for the rest of the chat. A refused command is
  never offered: allowing one could run anything.

- Nothing can be written, so every input goes to `heft` in a heredoc. JSON
  in one is refused: a comma inside braces reads as brace expansion, which is
  why `--replace` also takes plain `--- old` / `--- new` blocks. The guide
  `agent-setup` writes sends agents to `/tmp`, so Ask leaves it out of the
  vault's instructions and keeps the reader's own text around it.
- A path named in a question is the reader's consent: a folder is added as it
  is, a file as a copy in a folder of the chat's own, so naming one PDF does
  not open the folder it is in.

Ask is experimental and off until turned on in Settings ▸ Ask. Each question carries the
open note and any selection. A reply resumes the agent's own session, so it
remembers what it read; on another Mac, where that session is not, the
transcript is sent instead. Each run signs its proposals with its chat
(`HEFT_AGENT_NAME`), so chats answered at the same time keep their own.

The right sidebar's Ask view is the same window's chat from the same
`AgentRunner`, so a question asked in the bar goes on there (⌘J) without a
second run or copy; the bar stays the quick way in, the sidebar is where a
long answer has room beside the note it changes.

## Demo, in one screen

```bash
Scripts/run.sh --sandbox ~/Vaults/Demo
# then, in a terminal next to it:
claude "tighten the opening of Projects/Heft.md and add a Next section"
```

The banner appears while Claude is still talking.
