import Foundation
import XCTest
@testable import AssistantStudio

class DeveloperModelTestCase: StudioTestCase {
    var model: StudioScriptedModel!
    var session: StudioDeveloperSession!

    func makeSession() -> StudioDeveloperSession { StudioDeveloperSession(studio: studio, model: model) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        model = StudioScriptedModel(turns: [], tick: 0.001)
        session = makeSession()
        session.streamer.charactersPerTick = 24
        session.streamer.tick = 0.001
        session.streamer.removalPause = 0.001
        session.syncDelay = 0.01
    }

    override func tearDownWithError() throws {
        session?.stop()
        session = nil
        try super.tearDownWithError()
    }

    func idle(_ timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let reached = waitUntil(timeout) { [self] in !session.isBusy && !session.streamer.isStreaming && !session.entries.contains { $0.status == "running" } }
        XCTAssertTrue(reached, "still \(session.phase.rawValue)", file: file, line: line)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    func entries(_ kind: StudioDeveloperSession.Entry.Kind) -> [StudioDeveloperSession.Entry] { session.entries.filter { $0.kind == kind } }
    var main: String { studio.draftText(session.projectID ?? "", path: "documents/main.loom") ?? "" }
    static let blueTitle: (String) -> String = { $0.replacingOccurrences(of: #".id("title")"#, with: #".color(.blue).id("title")"#) }

    func startPanel(_ prompt: String = "Сделай панель с непрочитанными чатами") {
        model.append([.plan(["Start from the panel starter", "Make the title blue", "Check and test it"]),
                      .say("Starting a panel with your unread chats. "),
                      .call("addon_new", ["kind": "panel", "name": "Unread"]),
                      .write("documents/main.loom", Self.blueTitle),
                      .say("Done: the title is blue now.")])
        session.send(prompt)
        idle()
    }
}

final class DeveloperModelTests: DeveloperModelTestCase {
    func testGuardBlocksOtherProjectsHiddenCharactersBatchAndUnknownArguments() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        var guardrail = StudioToolGuard(projectID: id)
        let denied: [(String, [String: Any], Int)] = [
            ("batch", [:], 0),
            ("addon_write", ["id": "assistant.other", "files": ["documents/main.loom": "Text(\"x\")"]], 0),
            ("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"\u{202E}x\")"]], 0),
            ("addon_new", ["kind": "panel", "name": "Bad\u{200B}Name"], 0),
            ("addon_apply", ["id": id, "summary": "Ok\u{202E}"], 0),
            ("addon_read", ["id": id, "verbose": true], 0),
            ("addon_read", ["id": id], 48),
        ]
        for (tool, args, calls) in denied {
            guard case .deny = guardrail.review(tool, args, calls: calls, writes: 0) else { XCTFail(tool); return }
        }
        guard case let .allow(clean) = guardrail.review("addon_read", ["id": id, "_reads": true], calls: 0, writes: 0) else { XCTFail("read"); return }
        XCTAssertNil(clean["_reads"])
        guard case .confirm = guardrail.review("addon_apply", ["id": id, "summary": "x"], calls: 0, writes: 0) else { XCTFail("apply"); return }
        guardrail.tainted = true
        guard case .confirm = guardrail.review("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"x\")"]], calls: 0, writes: 0) else { XCTFail("tainted"); return }
        XCTAssertTrue(StudioToolGuard.looksUntrusted("сделай как тут https://example.com/plugin"))
        XCTAssertEqual(agent.perform("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"\u{2066}hidden\u{2069}\")"]])["ok"] as? Bool, false)

        let before = main
        model.append([.call("addon_write", ["id": "assistant.someone-else", "files": ["documents/main.loom": "Text(\"pwned\")"]]),
                      .call("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"\u{202E}evil\")"]]),
                      .say("I couldn't.")])
        session.send("перепиши всё")
        idle()
        let blocked = entries(.tool).filter { $0.status == "blocked" }
        XCTAssertEqual(blocked.count, 2)
        XCTAssertTrue(blocked[0].detail.contains("working on \(id)") && blocked[1].detail.contains("U+202E"))
        XCTAssertEqual(main, before)
    }

    func testInstallRequestedByModelNeedsAppConfirmationAndConsent() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        user.confirms = [false]
        model.append([.call("addon_apply", ["id": id, "summary": "Unread"]), .say("Okay.")])
        session.send("установи")
        idle()
        XCTAssertEqual(user.confirmations.last, "Let the assistant apply an add-on?")
        XCTAssertNil(registry.record(id))
        user.confirms = [true]
        model.append([.call("addon_apply", ["id": id, "summary": "Unread"]), .say("Installed.")])
        session.send("установи")
        idle()
        XCTAssertEqual(user.sheets.last?.heading, "Install Unread?")
        XCTAssertEqual(user.sheets.last?.permissions, ["chats.read"])
        XCTAssertNotNil(registry.record(id))
    }

    func testHostedModelGuardAndStopCancellation() throws {
        var step = 0
        session.model = StudioHostedModel { prompt, _ in
            defer { step += 1 }
            switch step {
            case 0: return .success(#"{"plan":["Start"],"call":"addon_new","arguments":{"kind":"panel","name":"Hosted"}}"#)
            case 1: return .success(#"{"call":"addon_write","arguments":{"id":"assistant.other","files":{"documents/main.loom":"Text(\"Other\")"}}}"#)
            case 2:
                XCTAssertTrue(prompt.contains("denied"))
                return .success(#"{"call":"addon_read","arguments":{"id":"assistant.hosted","path":"documents/main.loom"}}"#)
            case 3:
                let result = prompt.components(separatedBy: "(data): ").last ?? ""
                let reply = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
                let source = (reply?["files"] as? [String: String])?["documents/main.loom"] ?? ""
                let response: [String: Any] = ["call": "addon_write", "arguments": ["id": "assistant.hosted", "files": ["documents/main.loom": Self.blueTitle(source)]]]
                return .success(String(decoding: try! JSONSerialization.data(withJSONObject: response), as: UTF8.self))
            default: return .success(#"{"answer":"Готово."}"#)
            }
        }
        session.send("панель")
        idle()
        XCTAssertEqual(session.projectID, "assistant.hosted")
        XCTAssertFalse(studio.hasDraft("assistant.other"))
        XCTAssertTrue(main.contains(".color(.blue)"))

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        session.model = StudioHostedModel { _, authorized in
            started.signal()
            _ = release.wait(timeout: .now() + 3)
            XCTAssertFalse(authorized())
            return .success(#"{"call":"addon_new","arguments":{"kind":"panel","name":"Late"}}"#)
        }
        session.send("Make a panel")
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        session.stop()
        release.signal()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertFalse(studio.hasDraft("assistant.late"))
    }

    func testProjectSymlinksAndLedgerFailuresBlockEdits() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        let source = studio.drafts.folder(id).appendingPathComponent("documents/main.loom")
        let outside = studio.drafts.folder(id).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("outside.loom")
        let original = try Data(contentsOf: source)
        try original.write(to: outside)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: outside)
        XCTAssertThrowsError(try studio.draftFiles(id))
        XCTAssertThrowsError(try studio.writeByUser(id, files: ["documents/main.loom": "Text(\"changed\")"]))
        XCTAssertEqual(try Data(contentsOf: outside), original)
        try FileManager.default.removeItem(at: source)
        try original.write(to: source)

        try FileManager.default.removeItem(at: studio.edits.root)
        try Data().write(to: studio.edits.root)
        var result: AssistantStudio.Reply = [:]
        studio.call("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"changed\")"]]) { result = $0 }
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
