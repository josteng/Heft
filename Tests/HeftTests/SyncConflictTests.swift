import Foundation
import Testing
@testable import Heft
@testable import HeftCore

/// Two versions of a note iCloud kept apart, put back together.
@Suite("Lines iCloud set aside")
struct SyncConflictTests {

    // MARK: - Merging

    @Test("A day's log gets back the lines only the other version has, in time order")
    func dailyLog() {
        let current = """
        ## Goals
        - Send survey
        - Book holiday
        - Water plants

        ## Log
        - 10:17 Got up
        - [x] 14:06 Called Sam
        - 15:30 Study session (1h 30m)
        <!-- log -->

        """
        let other = """
        ## Goals
        - [x] Book holiday
        - Water plants

        ## Log
        - 10:17 Got up
        - 11:16 Sent survey (11m)
        - 13:41 Started minutes (5m)
        <!-- log -->

        """
        #expect(ConflictMerge.combine(current: current, other: other) == """
        ## Goals
        - Send survey
        - [x] Book holiday
        - Water plants

        ## Log
        - 10:17 Got up
        - 11:16 Sent survey (11m)
        - 13:41 Started minutes (5m)
        - [x] 14:06 Called Sam
        - 15:30 Study session (1h 30m)
        <!-- log -->

        """)
    }

    @Test("An inbox that runs newest first keeps that order")
    func newestFirst() {
        let merged = ConflictMerge.combine(
            current: "- 12:00 noon\n- 09:00 nine\n", other: "- 10:00 ten\n- 08:00 eight\n")
        #expect(merged == "- 12:00 noon\n- 10:00 ten\n- 09:00 nine\n- 08:00 eight\n")
    }

    @Test("The longer of two versions of one line is kept, whichever side has it")
    func continuedLine() {
        #expect(ConflictMerge.combine(current: "- 20:17 Arrived home\n", other: "- 20:17 Arrived home and cooked\n")
            == "- 20:17 Arrived home and cooked\n")
        #expect(ConflictMerge.combine(current: "- 20:17 Arrived home and cooked\n", other: "- 20:17 Arrived home\n")
            == "- 20:17 Arrived home and cooked\n")
    }

    @Test("A moved line, blank lines and an unchecked box add nothing", arguments: [
        ("a\nb\nc\n", "c\na\nb\n"),
        ("a\nb\n", "a\n\n\n\nb\n"),
        ("- [x] a task\n", "- [ ] a task\n"),
        ("- [x] a task\n", "- a task\n"),
        ("a\nb", "a\n"),
    ])
    func nothingNew(current: String, other: String) {
        #expect(ConflictMerge.combine(current: current, other: other) == current)
    }

    @Test("CRLF line endings survive, and the added line has them too")
    func windowsLines() {
        #expect(ConflictMerge.combine(current: "a\r\nb\r\n", other: "a\nnew\nb\n") == "a\r\nnew\r\nb\r\n")
    }

    /// The promise the versions are let go on: every line of both sides is
    /// in the result, or a longer line that begins with it.
    @Test("No line of either side is ever missing from the result")
    func nothingLost() {
        var random = SystemRandomNumberGenerator()
        let words = ["- 09:10 bread and milk", "- 09:10 bread and milk, eggs", "- [ ] sweep floor", "- [x] sweep floor",
                     "- 11:00 lunch outside", "# Day", "", "- ", "loose words here", "loose words here too", "\t- 10:05 nested one"]
        func plain(_ line: String) -> String {
            line.replacingOccurrences(of: "[x] ", with: "").replacingOccurrences(of: "[ ] ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "- \t"))
        }
        for _ in 0..<2000 {
            let sides = (0..<2).map { _ in
                (0..<Int.random(in: 0...8, using: &random)).map { _ in words.randomElement(using: &random)! }
            }
            let merged = ConflictMerge.combine(
                current: sides[0].joined(separator: "\n"), other: sides[1].joined(separator: "\n"))
            let kept = merged.components(separatedBy: "\n").map(plain)
            for line in sides.joined() where !plain(line).isEmpty {
                #expect(kept.contains { $0.hasPrefix(plain(line)) }, "\(sides) lost \(line) in \(merged)")
            }
        }
    }

    // MARK: - Collecting

    private final class Calls { var resolved = 0 }

    private func vault(_ text: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeftConflicts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try text.write(to: root.appendingPathComponent("Day.md"), atomically: true, encoding: .utf8)
        return root
    }

    private func version(_ text: String, _ calls: Calls, device: String = "Laptop") -> SyncConflicts.Version {
        .init(text: text, device: device, savedAt: Date(timeIntervalSince1970: 0)) { calls.resolved += 1 }
    }

    @Test("A set-aside version becomes a proposal, and only then is let go")
    func collects() throws {
        let root = try vault("- 09:00 a\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        let later = SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("- 08:00 b\n", calls)] }
        let waiting = try #require(ProposalStore.all(in: root).first)
        #expect(later.isEmpty)
        #expect(calls.resolved == 1)
        #expect(waiting.isSyncConflict)
        #expect(waiting.agent == "Laptop")
        #expect(waiting.body == "- 08:00 b\n- 09:00 a\n")
        #expect(try String(contentsOf: root.appendingPathComponent("Day.md"), encoding: .utf8) == "- 09:00 a\n")
    }

    @Test("A version with nothing of its own is let go without asking")
    func nothingToAsk() throws {
        let root = try vault("a\nb\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("a\n", calls)] }
        #expect(ProposalStore.all(in: root).isEmpty)
        #expect(calls.resolved == 1)
    }

    @Test("A version stays unresolved when its proposal cannot be written")
    func writeFails() throws {
        let root = try vault("a\n")
        defer { try? FileManager.default.removeItem(at: root) }
        // A file where the folder has to go.
        try "".write(to: root.appendingPathComponent(".heft"), atomically: true, encoding: .utf8)
        let calls = Calls()
        let later = SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("b\n", calls)] }
        #expect(calls.resolved == 0)
        #expect(later == ["Day.md"])
    }

    @Test("An agent's proposal on the note is left alone and the version waits")
    func waitsForAgent() throws {
        let root = try vault("a\n")
        defer { try? FileManager.default.removeItem(at: root) }
        try ProposalStore.write(
            Proposal(id: "agents", notePath: "Day.md", base: "a\n", body: "a!\n", agent: "x", summary: "s"), in: root)
        let calls = Calls()
        let later = SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("b\n", calls)] }
        #expect(later == ["Day.md"])
        #expect(calls.resolved == 0)
        #expect(ProposalStore.all(in: root).map(\.id) == ["agents"])
    }

    @Test("A second version joins the proposal still waiting")
    func joins() throws {
        let root = try vault("- 09:00 a\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Calls()
        SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("- 08:00 b\n", calls)] }
        SyncConflicts.collect(among: ["Day.md"], in: root) { _ in [version("- 10:00 c\n", calls, device: "Phone")] }
        let all = ProposalStore.all(in: root)
        #expect(all.count == 1)
        #expect(all.first?.body == "- 08:00 b\n- 09:00 a\n- 10:00 c\n")
        #expect(calls.resolved == 2)
    }

    @Test("Only changed notes are asked about between the full looks")
    func due() async {
        let watch = SyncConflicts.Watch()
        func print(_ time: Double) -> FileFingerprint {
            FileFingerprint(size: 1, modified: Date(timeIntervalSince1970: time))
        }
        let start = Date(timeIntervalSince1970: 0)
        #expect(await watch.due([("a", print(1)), ("b", print(1))], now: start) == ["a", "b"])
        #expect(await watch.due([("a", print(1)), ("b", print(2))], now: start + 1) == ["b"])
        #expect(await watch.due([("a", print(1)), ("b", print(2))], now: start + 301) == ["a", "b"])
    }

    @Test("The regular check asks about notes whose file did not change")
    func everything() async throws {
        let root = try vault("a\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let watch = SyncConflicts.Watch()
        let tree = VaultScanner.scan(root: root)
        #expect(await watch.collect(from: tree, in: root))
        #expect(await !watch.collect(from: tree, in: root))
        #expect(await watch.collect(from: tree, in: root, everything: true))
        #expect(await watch.collect(paths: ["Day.md"], in: root))
    }

    // MARK: - Accepting

    @Test("Accepting a proposal keeps a line captured after it was made", arguments: [true, false])
    @MainActor
    func acceptKeepsNewer(isSyncConflict: Bool) async throws {
        let root = try vault("- 09:00 a\n- 14:00 d\n")
        defer { try? FileManager.default.removeItem(at: root) }
        try ProposalStore.write(Proposal(
            notePath: "Day.md", base: "- 09:00 a\n- 14:00 d\n", body: "- 09:00 a\n- 11:00 b\n- 14:00 d\n",
            agent: "Laptop", summary: "s", isSyncConflict: isSyncConflict), in: root)
        let note = root.appendingPathComponent("Day.md")
        try "- 09:00 a\n- 14:00 d\n- 16:00 e\n".write(to: note, atomically: true, encoding: .utf8)
        let model = AppModel(registry: VaultRegistry(),
                             descriptor: WorkspaceDescriptor(vaultPath: root.path, notePath: nil))
        defer { model.closeWorkspace() }
        model.refreshProposals()
        let waiting = try #require(model.pendingProposals.edits.first)
        #expect(waiting.diff(against: "- 09:00 a\n- 14:00 d\n- 16:00 e\n").removedLines == 0)
        model.acceptAll(waiting)
        #expect(try String(contentsOf: note, encoding: .utf8) == "- 09:00 a\n- 11:00 b\n- 14:00 d\n- 16:00 e\n")
    }

    @Test("A conflict stays one after some of it is decided, and old files are not")
    func survivesSettling() throws {
        let root = try vault("a\nm\nz\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let proposal = Proposal(notePath: "Day.md", base: "a\nm\nz\n", body: "a\nb\nm\ny\nz\n",
                                agent: "Laptop", summary: "s", isSyncConflict: true)
        try ProposalStore.write(proposal, in: root)
        let out = try ProposalStore.settle(proposal, currentText: "a\nm\nz\n", accepted: [], rejected: [0], in: root)
        #expect(out.remaining?.isSyncConflict == true)
        let old = try JSONDecoder().decode(Proposal.self, from: Data(#"{"id":"x","notePath":"A.md","base":"","body":"b"}"#.utf8))
        #expect(!old.isSyncConflict)
    }
}
