import AppKit
import AssistantStudioEditor
import CryptoKit
import LoomAssetServer
import LoomCompiler
import LoomCore
@_spi(LoomPluginTools) import LoomPlugins
import LoomTools
@_spi(LoomTools) import LoomUI
import XCTest
@testable import AssistantStudio

class DeveloperTestCase: DeveloperModelTestCase {
    var workbench: StudioWorkbench!
    var editor: LoomEditorView!
    var window: NSWindow!
    var sources: [String] = []
    var marks = 0
    var editorObservation: LoomEditorObservation?

    override func makeSession() -> StudioDeveloperSession {
        _ = NSApplication.shared
        workbench = StudioWorkbench(studio: studio, model: model)
        return workbench.session
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        LoomPluginArchive.installLocalParser(archive: LoomAssetArchiveParser.files, installed: LoomAssetArchiveParser.installedFiles)
        editor = LoomEditorView(workbench.configuration(), frame: NSRect(x: 0, y: 0, width: 1400, height: 820))
        window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        editorObservation = editor.observe { [weak self] editor, change in
            guard let self, change == .source else { return }
            self.sources.append(editor.source)
            if editor.assistantMarks.caretVisible { self.marks += 1 }
        }
    }

    override func tearDownWithError() throws {
        editorObservation = nil; session?.stop(); window?.close()
        window = nil; editor = nil; workbench = nil
        try super.tearDownWithError()
    }
}

final class DeveloperSessionTests: DeveloperTestCase {
    func testPromptStreamsEditsIntoTheEditorAndUndoRestores() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        XCTAssertEqual(id, "assistant.unread")
        XCTAssertTrue(main.contains(".color(.blue)") && editor.source == main)
        XCTAssertGreaterThan(sources.count, 10)
        XCTAssertGreaterThan(marks, 5)
        XCTAssertTrue(waitUntil(2) { !self.editor.assistantMarks.caretVisible })
        XCTAssertTrue(waitUntil(5) { self.editor.compiledCurrentSource })
        XCTAssertTrue(StudioCapture.texts(try XCTUnwrap(editor.preview)).contains("Unread"))
        XCTAssertTrue(entries(.plan).last?.items.allSatisfy(\.done) == true)
        XCTAssertEqual(entries(.attempt).last?.status, "passed")
        let capture = try XCTUnwrap(entries(.capture).last)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(capture.day)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(capture.night)))
        XCTAssertEqual(entries(.assistant).last?.title, "Starting a panel with your unread chats. Done: the title is blue now.")
        XCTAssertEqual(studio.edits.entries(id).map(\.actor), ["assistant", "assistant"])

        let seq = try XCTUnwrap(entries(.tool).first { $0.title == "Wrote documents/main.loom" }?.seq)
        session.undo(seq)
        idle()
        XCTAssertFalse(main.contains(".color(.blue)"))
        XCTAssertEqual(entries(.tool).first { $0.seq == seq }?.status, "undone")
        let history = studio.edits.entries(id)
        XCTAssertEqual(history.last?.actor, "undo")
        session.undo(history.last!.seq)
        idle()
        XCTAssertTrue(main.contains(".color(.blue)"))
    }

    func testSelfRepairFixesCompileErrorAndExhaustsOnPersistentTestFailure() throws {
        startPanel()
        model.append([.say("Adding a chart. "), .write("documents/main.loom") { $0.replacingOccurrences(of: "    SectionGap()\n", with: "    Chartt(type: .bars)\n    SectionGap()\n") }])
        model.append([.dynamic { context in
            XCTAssertTrue(context.request.prompt.contains("Attempt 2 of"))
            return [.write("documents/main.loom") { $0.replacingOccurrences(of: "Chartt(type: .bars)\n    ", with: "PieChart([[\"id\": \"a\", \"count\": 2, \"color\": \"blue\"]]).frame(height: 120).id(\"chart\")\n    ") }]
        }])
        session.send("добавь график")
        idle()
        let attempts = entries(.attempt)
        XCTAssertEqual(attempts.map(\.status), ["passed", "failed", "passed"])
        XCTAssertTrue(main.contains("PieChart") && session.phase == .idle)

        session.maxRepairAttempts = 1
        model.append([.write("documents/main.loom") { $0.replacingOccurrences(of: #"Header(text: "Unread")"#, with: #"Header(text: "Непрочитанные")"#) }])
        model.append([.dynamic { context in
            XCTAssertTrue(context.request.prompt.contains("lists chats with unread messages"))
            return [.say("Trying again.")]
        }])
        session.send("переименуй заголовок")
        idle()
        XCTAssertEqual(entries(.attempt).suffix(2).map(\.status), ["failed", "failed"])
        XCTAssertEqual(session.phase, .failed)
    }

    func testClosingBeforeSyncSavesTheLastEditWithoutTheEditor() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        var editing: StudioDeveloperSession? = StudioDeveloperSession(studio: studio, model: model, projectID: id)
        editing?.syncDelay = 60
        var surface: StudioEditorAdapter? = StudioEditorAdapter()
        editing?.surface = surface
        let updated = main + "\n// last edit"
        surface?.onUserEdit?(main + "\n// first edit")
        surface?.onUserEdit?(updated)
        surface = nil
        XCTAssertNotEqual(main, updated)
        editing = nil
        XCTAssertEqual(main, updated)
        XCTAssertEqual(studio.edits.entries(id).last?.actor, "user")
    }

    func testDelayedHandEditDoesNotOverwriteANewerSave() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        session.syncDelay = 60
        let newer = main + "\n// saved by another editor"
        editor.replaceSource(in: NSRange(location: 0, length: 0), with: "// local\n")
        try studio.writeByUser(id, files: ["documents/main.loom": newer])
        session.flushUserEdits()
        XCTAssertEqual(main, newer)
    }

    func testStopMidStreamThenHandEditAndFileModeSwitching() throws {
        startPanel()
        session.streamer.charactersPerTick = 1
        session.streamer.tick = 0.005
        model.append([.write("documents/main.loom") { $0 + "\nText(\"A long footer that takes a while to type out character by character\").font(size: 11).id(\"footer\")\n" }])
        session.send("add a footer")
        XCTAssertTrue(waitUntil(5) { self.session.streamer.isStreaming && self.session.streamer.writtenCharacters > 20 })
        XCTAssertFalse(editor.isCodeEditable)
        session.stop()
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertTrue(editor.isCodeEditable && editor.source == main)
        let marker = "// tuned by hand"
        editor.replaceSource(in: NSRange(location: 0, length: 0), with: marker + "\n")
        XCTAssertTrue(waitUntil(2) { self.main.hasPrefix(marker) })
        XCTAssertEqual(studio.edits.entries(try XCTUnwrap(session.projectID)).last?.actor, "user")
        session.streamer.charactersPerTick = 32; session.streamer.tick = 0.001
        model.append([.dynamic { context in
            XCTAssertTrue(context.request.prompt.contains("tuned by hand"))
            return [.write("documents/main.loom") { $0.replacingOccurrences(of: ".color(.blue)", with: ".color(.green)") }]
        }])
        session.send("зелёным")
        idle()
        XCTAssertTrue(main.hasPrefix(marker) && main.contains(".color(.green)"))

        session.open(file: "plugin.json")
        XCTAssertTrue(editor.statusText.hasPrefix("✓"))
        editor.replaceSource(in: NSRange(location: 0, length: (editor.source as NSString).length), with: "{")
        XCTAssertTrue(editor.statusText.hasPrefix("✗"))
        editor.setSource(studio.draftText(session.projectID!, path: "plugin.json")!)
        session.open(file: "tests/main.test.loom")
        XCTAssertTrue(editor.source.contains("test \"lists chats with unread messages\""))
        session.open(file: "documents/main.loom")
        XCTAssertTrue(waitUntil(5) { self.editor.compiledCurrentSource })
    }

    func testBuildExportsIntegritySignedPackageAndInstallsThroughConsent() throws {
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        let build = try XCTUnwrap(session.build())
        let folder = root.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("unread.loomplugin")
        let export = try XCTUnwrap(session.export(to: url))
        let files = try LoomPluginArchive.files(try Data(contentsOf: url))
        XCTAssertEqual(files.keys.sorted(), ["documents/main.loom", "integrity.sha256", "plugin.json"])
        XCTAssertEqual(export.digest, build.digest)
        XCTAssertEqual(try LoomPluginPackage(archive: export.archive).digest, export.digest)
        var tampered = files
        tampered["documents/main.loom"] = Data((String(decoding: files["documents/main.loom"]!, as: UTF8.self) + "\n").utf8)
        XCTAssertThrowsError(try LoomPluginPackage(files: tampered))
        if #available(macOS 10.15, *) {
            let key = Curve25519.Signing.PrivateKey()
            let signed = try XCTUnwrap(session.export(to: folder.appendingPathComponent("signed.loomplugin"),
                                                      sign: { LoomPluginSignature(keyID: "dev", signature: try key.signature(for: $0)) },
                                                      verifier: LoomPluginPackage.ed25519(keys: ["dev": key.publicKey.rawRepresentation])))
            XCTAssertNotNil(signed.signer)
            XCTAssertEqual(signed.digest, export.digest)
        }
        session.install()
        idle()
        XCTAssertEqual(registry.record(id)?.grants, ["chats.read"])
    }
}
