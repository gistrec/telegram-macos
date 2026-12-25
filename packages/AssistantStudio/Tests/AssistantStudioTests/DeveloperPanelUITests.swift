import AppKit
import LoomCore
import LoomPlugins
import LoomTools
@_spi(LoomTools) import LoomUI
import PlatformServices
import XCTest
@_spi(StudioLab) @testable import AssistantStudio

final class DeveloperPanelUITests: DeveloperTestCase {
    override var requiresTrustedInstall: Bool { true }
    var pluginPanel: StudioPluginPanel { workbench.pluginPanel }
    var bubble: StudioFloatingBubble { workbench.bubble }

    func element(_ id: String, in view: LoomView) -> Element? {
        view.updateNow()
        return view.elements(where: { $0.style.id == id }, limit: 1).first
    }

    func tap(_ id: String, in view: LoomView, file: StaticString = #filePath, line: UInt = #line) {
        guard let target = element(id, in: view) else { XCTFail("no element \(id)", file: file, line: line); return }
        view.tap(target)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }

    func type(_ text: String, into id: String, in view: LoomView, file: StaticString = #filePath, line: UInt = #line) {
        view.reveal(id: id, animated: false, flash: false)
        guard let target = element(id, in: view) else { XCTFail("no field \(id)", file: file, line: line); return }
        XCTAssertTrue(view.automationType(text, into: target), file: file, line: line)
        view.updateNow()
    }

    func testFloatingBubbleDrawsItsShadowInLoomAndLetsClicksThroughItsMargin() {
        let margin = StudioBubbleLayout.margin
        let card = StudioBubbleLayout.cardSize
        XCTAssertEqual(bubble.view.frame.size, NSSize(width: card.width + 2 * margin, height: card.height + 2 * margin))
        XCTAssertTrue(bubble.view.passesThroughUnpainted)
        bubble.view.updateNow()
        XCTAssertFalse(bubble.view.takesClick(at: CGPoint(x: margin / 2, y: margin / 2)))
        XCTAssertTrue(bubble.view.takesClick(at: CGPoint(x: bubble.view.bounds.midX, y: bubble.view.bounds.midY)))
    }

    func testPluginPanelStarterFormAssetsExportAndSandboxRun() throws {
        editor.openPluginPanel()
        type("Звёзды", into: "starter.name", in: pluginPanel.view)
        tap("new:panel", in: pluginPanel.view)
        idle()
        let id = try XCTUnwrap(session.projectID)
        XCTAssertEqual(id, "assistant.zvezdy")
        tap("perm:messages.read", in: pluginPanel.view)
        type("Show messages", into: "form.reason", in: pluginPanel.view)
        tap("form.setReason", in: pluginPanel.view)
        type("Unread", into: "form.entryTitle", in: pluginPanel.view)
        tap("addEntry:chatListBadge", in: pluginPanel.view)
        tap("addL10n", in: pluginPanel.view)
        XCTAssertEqual(session.currentPath, "l10n/en.json")
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.systemBlue.setFill(); $0.fill(); return true }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        pluginPanel.importAssetSource = { ("icon.png", png) }
        tap("importAsset", in: pluginPanel.view)
        XCTAssertTrue(session.files.contains("assets/icon.png"))
        type("api.example.com", into: "form.networkHost", in: pluginPanel.view)
        tap("form.addHost", in: pluginPanel.view)
        type("Fetch rates", into: "form.reason", in: pluginPanel.view)
        tap("form.setReason", in: pluginPanel.view)
        tap("required:network:api.example.com", in: pluginPanel.view)
        let folder = root.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pluginPanel.exportDirectory = folder
        tap("build", in: pluginPanel.view)
        tap("export", in: pluginPanel.view)
        let exported = folder.appendingPathComponent("zvezdy.loomplugin")
        let members = try LoomPluginArchive.files(Data(contentsOf: exported))
        XCTAssertTrue(members.keys.contains("assets/icon.png") && members.keys.contains("l10n/en.json"))
        XCTAssertFalse(members.keys.contains { $0.hasPrefix("tests/") || $0.hasSuffix(".loomb") })
        XCTAssertThrowsError(try registry.prepare(try LoomPluginPackage(archive: Data(contentsOf: exported))))
        tap("run:panel", in: pluginPanel.view)
        let stage = try XCTUnwrap(pluginPanel.stage)
        let window = try XCTUnwrap(stage.window)
        XCTAssertTrue(Platform.current.application.windowState(window).isOrderedIn)
        XCTAssertNotNil(stage.stage.pluginView)
        stage.close()
        XCTAssertNil(stage.stage.pluginView)
        XCTAssertFalse(Platform.current.application.windowState(window).isOrderedIn)
    }

    func testDeveloperWindowKeepsExportAvailableWhenDraftInstallationIsDisabled() throws {
        studio.environment.allowsDraftInstallation = false
        startPanel()
        let id = try XCTUnwrap(session.projectID)
        editor.openPluginPanel()
        XCTAssertNotNil(element("build", in: pluginPanel.view))
        XCTAssertNotNil(element("export", in: pluginPanel.view))
        XCTAssertNil(element("install", in: pluginPanel.view))
        XCTAssertEqual(editor.toolbarActions?.state?().install, .disabled)
        let folder = root.appendingPathComponent("unsigned-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pluginPanel.exportDirectory = folder
        tap("build", in: pluginPanel.view)
        tap("export", in: pluginPanel.view)
        XCTAssertNoThrow(try LoomPluginPackage(archive: Data(contentsOf: folder.appendingPathComponent("unread.loomplugin"))))
        session.install()
        XCTAssertEqual(agent.perform("addon_apply", ["id": id, "summary": "Install draft"])["ok"] as? Bool, false)
        XCTAssertTrue(user.sheets.isEmpty)
        XCTAssertNil(registry.record(id))
    }
}
