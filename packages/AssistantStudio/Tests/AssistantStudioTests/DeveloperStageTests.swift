import Foundation
import LoomCore
import LoomPlugins
@_spi(LoomTools) import LoomUI
import XCTest
@_spi(StudioLab) @testable import AssistantStudio

final class DeveloperStageTests: StudioTestCase {
    func package(_ kind: String) throws -> LoomPluginPackage {
        let id = "assistant.stage-" + kind.replacingOccurrences(of: "_", with: "-")
        ok(agent.perform("addon_new", ["kind": kind, "name": "Stage", "id": id]))
        return try studio.compilePackage(id)
    }

    func testStageOpensAllKindsAndKeepsPluginInsideChromeBounds() throws {
        XCTAssertTrue(StudioStageSurface.allCases.allSatisfy { LoomPluginPoint(rawValue: $0.rawValue) != nil })
        let panel = try StudioStage(package: try package("panel"))
        try panel.open(entry: "panel", dark: false)
        XCTAssertEqual(panel.size, CGSize(width: 360, height: 480))
        let view = try XCTUnwrap(panel.pluginView)
        XCTAssertTrue(StudioCapture.texts(view).contains("Design Team"))
        for _ in 0..<12 { try panel.activate() }
        panel.chrome.frame = CGRect(origin: .zero, size: panel.contentSize)
        panel.chrome.updateNow()
        let stack = try XCTUnwrap(panel.chrome.element(id: "stage.chrome"))
        XCTAssertEqual(panel.contentSize.height, ceil(stack.frame.height) + panel.size.height + 14, accuracy: 0.5)
        XCTAssertTrue(panel.chrome.bounds.insetBy(dx: -0.5, dy: -0.5).contains(panel.chrome.convert(view.bounds, from: view)))

        let page = try StudioStage(package: try package("page"))
        try page.open(entry: nil, dark: false)
        XCTAssertEqual(page.sandbox.runtime.copyTextAction?(Array(repeating: "wrapping", count: 30).joined(separator: " ")), true)
        page.chrome.frame = CGRect(origin: .zero, size: page.contentSize)
        page.chrome.updateNow()
        let pageView = try XCTUnwrap(page.pluginView)
        XCTAssertTrue(page.chrome.bounds.insetBy(dx: -0.5, dy: -0.5).contains(page.chrome.convert(pageView.bounds, from: pageView)))

        let menu = try StudioStage(package: try package("menu_action"))
        try menu.open(entry: nil, dark: false)
        XCTAssertNil(menu.pluginView)
        try menu.activate()
        XCTAssertNotNil(menu.pluginView)

        let badge = try StudioStage(package: try package("chat_badge"))
        try badge.open(entry: nil, dark: false)
        XCTAssertFalse(badge.badges.isEmpty)

        let automation = try StudioStage(package: try package("automation"))
        try automation.open(entry: nil, dark: false)
        XCTAssertEqual(automation.runBackground()["ok"] as? Bool, true)
    }

    func testTheSandboxNeverWritesOrOpensURLs() throws {
        let stage = try StudioStage(package: try package("confirmed_action"))
        try stage.open(entry: nil, dark: false)
        if stage.pluginView == nil { try stage.activate() }
        let view = try XCTUnwrap(stage.pluginView)
        if let button = view.elements(where: { $0.kind == .button }, limit: 4).last {
            view.tap(button)
            _ = waitUntil(1) { !stage.log.filter { $0.contains("sandbox") }.isEmpty }
        }
        XCTAssertTrue(user.writeProposals.isEmpty)
    }
}

final class DeveloperUnitTests: XCTestCase {
    override func setUp() { StudioLabEnvironment.installFixtureMetadata() }

    func testManifestFormValidatesLikeTheInstaller() throws {
        var form = try StudioManifestForm(json: #"{"id": "assistant.x", "name": "X", "version": "1.0.0", "documents": {"main": "documents/main.loom"}, "permissions": [], "extensions": [{"id": "panel", "point": "floatingPanel", "document": "main", "title": "X"}]}"#)
        XCTAssertEqual(form.problems, [])
        form.addEntry(point: "newMessage", title: "")
        XCTAssertTrue(form.permissions.contains { $0.id == "messages.read" })
        XCTAssertTrue(form.problems.contains("Give messages.read a reason; the consent sheet shows it to the user"))
        form.setReason("Watch for mentions", for: "messages.read")
        XCTAssertEqual(form.problems, [])
        form.version = "1.0"
        XCTAssertFalse(form.problems.isEmpty)
    }
}
