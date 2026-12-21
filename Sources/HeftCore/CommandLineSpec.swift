import Foundation

/// The one description of Heft's command line.
///
/// Everything that needs to know what verbs exist reads this: `heft help`,
/// `heft help --json` for an agent, and the shell wrapper `install.sh`
/// generates, which forwards known verbs and treats anything else as a path
/// to open.
///
/// That last one is why this exists rather than a hand-written help text.
/// The wrapper's list was a second copy of the dispatch, and it drifted the
/// first time a verb was added: `heft export` became `heft open export` and
/// reported "no such file or folder: export" from a binary that handled the
/// verb perfectly well. A help text would have been a third copy and would
/// have rotted the same way.
public enum CommandLineSpec {

    public struct Flag: Sendable, Equatable, Codable {
        public let name: String
        /// A placeholder for the flag's argument, or nil when it is a switch.
        public let value: String?
        public let summary: String

        public init(_ name: String, value: String? = nil, _ summary: String) {
            self.name = name
            self.value = value
            self.summary = summary
        }

        public var usage: String { value.map { "\(name) \($0)" } ?? name }
    }

    public struct Verb: Sendable, Equatable, Codable {
        public let name: String
        /// Positional arguments, as they are written in usage.
        public let arguments: String
        public let summary: String
        public let flags: [Flag]
        /// True when the verb only reads, so it is safe against a live vault.
        public let isReadOnly: Bool
        /// True for verbs that report on Heft's internals rather than on the
        /// vault. They are listed apart, because `render` describing layout
        /// fragments and reserved heights means nothing to someone who just
        /// wants their notes, and putting it beside `export` and `find`
        /// implies it is for them.
        public let isDiagnostic: Bool

        public init(
            _ name: String, _ arguments: String, _ summary: String,
            flags: [Flag] = [], isReadOnly: Bool = true, isDiagnostic: Bool = false
        ) {
            self.name = name
            self.arguments = arguments
            self.summary = summary
            self.flags = flags
            self.isReadOnly = isReadOnly
            self.isDiagnostic = isDiagnostic
        }

        public var usage: String {
            "heft \(name)\(arguments.isEmpty ? "" : " \(arguments)")"
        }
    }

    public static let verbs: [Verb] = [
        Verb("open", "<path>", "Open a vault, folder or note. The default for a bare path.",
             isReadOnly: false),
        Verb("help", "[--json]", "This list. `--json` is the machine-readable form."),
        Verb("version", "", "Which Heft this is. Also `--version` and `-v`."),
        Verb("keys", "", "The app's keyboard shortcuts, so an agent can answer for them.",
             flags: [Flag("--all", "Every one, not just the ones worth memorising.")]),

        // Reading a vault
        Verb("files", "<vault>", "Every file in the vault, attachments included.", flags: [
            Flag("--notes", "Markdown only."),
            Flag("--by-use", "Most-used first, the order Quick Open opens on. As --sort used."),
            Flag("--sort", value: "used|recent|edited|name",
                 "Most used, last opened in Heft, last edited, or by name."),
            Flag("--by-agent", "What an agent has proposed changes to."),
            Flag("--scores", "Show each note's score."),
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
            Flag("--limit", value: "N", "Stop after N."),
        ]),
        Verb("find", "<vault> <query>", "Full-text search across the vault.", flags: [
            Flag("--limit", value: "N",
                 "How many lines to show. 40 by default, and it says when it withheld any."),
            Flag("--files", "Which notes matched and how often, rather than which lines."),
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("read", "<vault> <note>", "A note's source.", flags: [
            Flag("--lines", value: "N-M",
                 "Only those lines. A part does not count as having read the note."),
        ]),
        Verb("outline", "<vault> <note>", "The note's headings, with their lines.", flags: [
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("links", "<vault> <note>", "Links out of a note, resolved and unresolved.", flags: [
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("backlinks", "<vault> <note>", "Notes linking to this one, with context.", flags: [
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("search", "<vault> <query>",
             "Notes, folders and tags by name, ranked as ⌘T ranks them. Text is `find`.", flags: [
            Flag("--kinds", value: "notes,folders,tags", "Only these kinds."),
            Flag("--limit", value: "N", "Stop after N. Default 30."),
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("chats", "<vault> [query]", "Past Ask chats, the latest first, or those mentioning the query.", flags: [
            Flag("--read", value: "id", "That chat's questions and answers."),
            Flag("--limit", value: "N", "Stop after N. Default 20."),
            Flag("--json", "The same answer as JSON."),
        ]),
        Verb("tags", "<vault> [tag]", "Tags with counts, or the notes carrying one.", flags: [
            Flag("--json", "The same answer as JSON, so a path with a quote in it still parses."),
        ]),
        Verb("config", "<vault>", "The vault's settings, as JSON."),
        Verb("attachment", "<vault> <note> [filename]",
             "Where a file attached to that note goes, and the link to write.",
             flags: [Flag("--json", "The machine-readable form.")]),
        Verb("stats", "<vault>", "Index report: counts, timings, link resolution.",
             isDiagnostic: true),

        // Proposing changes
        Verb("propose", "<vault> <note>", "Propose a new body for a note, from stdin.", flags: [
            Flag("--summary", value: "s", "What the change is for."),
            Flag("--agent", value: "a", "Who is proposing. Defaults to claude-code."),
            Flag("--from", value: "file", "Read the body from a file instead of stdin."),
            Flag("--replace", "Take anchored old/new pairs as JSON instead of a whole body."),
            Flag("--delete", "Propose removing the file instead. Reads no body."),
            Flag("--move", value: "path", "Propose moving it there, repointing links."),
            Flag("--group", value: "s",
                 "Join these changes into one, by repeating the same words."),
            Flag("--replacing", value: "id",
                 "Take a pending proposal's place. Drops it and stores this instead."),
        ], isReadOnly: false),
        Verb("changes", "<vault> <note>",
             "What moved in a note since you last `read` it."),
        Verb("proposals", "<vault>", "What is waiting for review."),
        Verb("conflicts", "<vault> [note]",
             "Lines iCloud set aside when two devices wrote to one note.", flags: [
            Flag("--propose", "File them for review, as the app does by itself."),
        ], isReadOnly: false),
        Verb("diff", "<vault> <id>", "What one proposal would change."),
        Verb("drop", "<vault> <id>", "Discard a proposal.", isReadOnly: false),

        // Producing things
        Verb("export", "<vault> <note> <out.pdf>", "The rendered note as a PDF.", flags: [
            Flag("--text-size", value: "N", "Body size in points on the page. Default 12."),
            Flag("--paper", value: "a4|letter|legal|tabloid", "Page size. Default a4."),
            Flag("--landscape", "Turn the page sideways."),
            Flag("--margin", value: "narrow|normal|wide", "White space around the text."),
            Flag("--title", "Put the note's name at the top."),
            Flag("--palette", value: "vivid|muted", "Which palette colors are drawn in. Default vivid."),
            Flag("--heading-font", value: "system|new-york", "The face headings are set in. Default system."),
            Flag("--force", "Overwrite the output file if it is already there."),
        ], isReadOnly: false),
        Verb("capture", "<vault> <text>",
             "Append one timestamped line, the way Spotlight capture does.", flags: [
            Flag("--daily", "Today's daily note, at its log marker, rather than the inbox."),
            Flag("--to", value: "<note>", "That note instead of the inbox one."),
            Flag("--done", "As a ticked task, `- [x]`: a record of something finished."),
            Flag("--at", value: "<time>",
                 "That moment instead of now, in ISO 8601: the time on the line, "
                 + "filed where it would have gone then: under that day in the "
                 + "inbox, or with --daily in that day's note, in time order."),
            Flag("--", "The rest is the text, even where it starts with --. "
                 + "Any other flag capture does not know is refused."),
        ], isReadOnly: false),
        Verb("daily", "<vault> [YYYY-MM-DD]", "Create a daily note from the template.",
             isReadOnly: false),
        Verb("rename", "<vault> <path> <new>",
             "Rename a note, attachment or folder, repointing the links into it. "
             + "Needs --now, since it writes without review; `propose --move` is the "
             + "reviewed form.", flags: [
            Flag("--dry-run", "Say what would change, and change nothing."),
            Flag("--now", "Rename immediately, unreviewed."),
        ], isReadOnly: false),
        Verb("spell", "<vault> [note]",
             "What the editor underlines: spelling and grammar, skipping code, math, "
             + "tags and link destinations. The whole vault if no note is named.", flags: [
            Flag("--limit", value: "N", "Stop after N findings."),
            Flag("--no-grammar", "Spelling only, without the grammar pass."),
            Flag("--json", "Machine-readable, one object per finding."),
        ]),
        Verb("render", "<vault> <note> [caret]",
             "What the live surface would draw, fragment by fragment.",
             isDiagnostic: true),
        Verb("agent-setup", "<vault>", "Write CLAUDE.md and AGENTS.md so an agent there proposes.",
             isReadOnly: false),
    ]

    /// A verb's arguments split into the positional ones and the flags.
    ///
    /// Every other command line takes its flags in any position, so an agent
    /// writes them that way. Taking the output path by index instead meant
    /// `export <vault> <note> --force <path>` treated `--force` as the path
    /// and wrote a PDF to a file of that name, in the working directory,
    /// silently. Which flags swallow the argument after them is already
    /// declared here, so this is the one place that can answer it.
    public static func split(
        _ arguments: [String], forVerb name: String
    ) -> (positional: [String], flags: [String]) {
        let takesValue = Set(
            (verb(named: name)?.flags ?? []).filter { $0.value != nil }.map(\.name)
        )
        var positional: [String] = []
        var flags: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            guard argument.hasPrefix("--") else {
                positional.append(argument)
                index += 1
                continue
            }
            flags.append(argument)
            // Its value goes with it, and is not a positional. Without this,
            // `--paper a4` would offer `a4` as the output path.
            if takesValue.contains(argument), index + 1 < arguments.count {
                flags.append(arguments[index + 1])
                index += 1
            }
            index += 1
        }
        return (positional, flags)
    }

    /// A verb's arguments read strictly, for a verb that writes without
    /// review: a flag it does not declare is refused rather than skipped,
    /// a flag that takes a value has to be given one, and everything after
    /// a lone `--` is text.
    ///
    /// `split` is forgiving, and for `capture` that wrote wrong lines and
    /// reported success: `--to --done` took `--done` for the note and went
    /// to the inbox, a flag from a newer Heft was ignored, and text that
    /// began with `--` vanished from the line.
    public static func parse(
        _ arguments: [String], forVerb name: String
    ) -> Result<(positional: [String], switches: Set<String>, values: [String: String]), ArgumentError> {
        let flags = verb(named: name)?.flags ?? []
        var positional: [String] = []
        var switches = Set<String>()
        var values: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if argument == "--" {
                positional.append(contentsOf: arguments[index...])
                break
            }
            guard argument.hasPrefix("--") else {
                positional.append(argument)
                continue
            }
            guard let flag = flags.first(where: { $0.name == argument }) else {
                return .failure(.unknown(argument))
            }
            guard flag.value != nil else {
                switches.insert(argument)
                continue
            }
            guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                return .failure(.missingValue(argument))
            }
            values[argument] = arguments[index]
            index += 1
        }
        return .success((positional, switches, values))
    }

    public enum ArgumentError: Error, Equatable {
        case unknown(String)
        case missingValue(String)
    }

    public static func verb(named name: String) -> Verb? {
        verbs.first { $0.name == name }
    }

    /// Whether these arguments are asking for help.
    ///
    /// **Never for no arguments at all.** That is how the Dock, Finder and
    /// `open` launch a Mac app, and treating it as a help request made the
    /// app print usage to a stdout nobody was reading and exit — one bounce
    /// in the Dock and no window. It shipped that way.
    ///
    /// A bare `heft` in a terminal does not reach this: the installed wrapper
    /// sends anything that is not a verb through `open`, so it arrives as
    /// `heft open` and starts the app, the way `code .` does.
    public static func wantsHelp(_ arguments: [String]) -> Bool {
        guard let first = arguments.first else { return false }
        return first == "help" || first == "--help" || first == "-h"
    }

    /// Whether the arguments ask which Heft this is.
    ///
    /// A flag as well as a verb, because every other command line answers
    /// `--version` and someone checking what they have installed should not
    /// have to guess which spelling this one wanted.
    public static func wantsVersion(_ arguments: [String]) -> Bool {
        guard let first = arguments.first else { return false }
        return first == "version" || first == "--version" || first == "-v"
    }

    /// The line `heft version` prints.
    ///
    /// Takes the numbers rather than reading `Bundle.main`, so that the shape
    /// of the line can be tested without the test bundle's own version
    /// standing in for the app's.
    public static func versionText(marketing: String?, build: String?) -> String {
        guard let marketing, !marketing.isEmpty else { return "heft (version unknown)" }
        guard let build, !build.isEmpty else { return "heft \(marketing)" }
        return "heft \(marketing) (build \(build))"
    }

    /// Newline-separated verb names. What `install.sh` bakes into the wrapper,
    /// so the wrapper cannot fall behind the binary.
    public static var verbNames: String {
        verbs.map(\.name).joined(separator: "\n")
    }

    public static func helpText() -> String {
        var lines = [
            "heft — a native macOS editor for a Markdown vault.",
            "",
            "  heft <path>                    open a vault, folder or note",
            "  heft help [--json]             this list",
            "",
        ]
        // Summaries all start in one column, flags included: a flag's line
        // begins six spaces in, so it needs that much less padding.
        let column = max(verbs.map(\.usage.count).max() ?? 0, 34)

        func describe(_ verb: Verb) {
            let usage = verb.usage.padding(toLength: column, withPad: " ", startingAt: 0)
            lines.append("  \(usage)  \(verb.summary)")
            for flag in verb.flags {
                let pad = String(repeating: " ", count: max(1, column - flag.usage.count - 2))
                lines.append("      \(flag.usage)\(pad)\(flag.summary)")
            }
        }

        for verb in verbs
        where verb.name != "open" && verb.name != "help" && !verb.isDiagnostic {
            describe(verb)
        }
        let diagnostics = verbs.filter(\.isDiagnostic)
        if !diagnostics.isEmpty {
            lines.append("")
            lines.append("Diagnostics — about Heft's rendering rather than about your notes:")
            diagnostics.forEach(describe)
        }
        lines.append("")
        lines.append("Verbs marked read-only in `heft help --json` are safe against a live vault.")
        return lines.joined(separator: "\n")
    }

    public static func helpJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(verbs),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }
}
