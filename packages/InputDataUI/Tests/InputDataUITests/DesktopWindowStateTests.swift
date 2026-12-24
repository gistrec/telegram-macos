#if !os(macOS)
import Foundation
import PlatformServices
import XCTest

final class DesktopWindowStateTests: XCTestCase {
    private final class Host: DesktopApplicationHost {
        private final class Native {}
        let windows: [AnyObject] = [Native()]
        var badge: String?
        var icon: PlatformApplicationIcon?
        let isRightToLeft = false, effectiveAppearance = PlatformAppearance.light, deviceModelName = ""
        let accentColor: PlatformDeviceRGBA? = nil
        func quit() {}
        func dispatchModalEvent(for window: AnyObject) -> Bool { false }
        func sendAction(named name: String, from sender: AnyObject?) -> Bool { false }
        func hide() {}
        func setActivationPolicy(_ policy: PlatformActivationPolicy) {}
        func makeStatusItem() -> PlatformStatusItem? { nil }
        func observeAppearance(_ handler: @escaping () -> Void) -> PlatformObservation { PlatformBlockObservation {} }
        func windowState(_ window: AnyObject) -> PlatformWindowState { PlatformWindowState(isKey: true, isVisible: true, isOrderedIn: true) }
        func windowHit(at point: CGPoint) -> PlatformWindowHit? { nil }
        func observeWindow(_ window: AnyObject, events: [PlatformWindowEvent], handler: @escaping (PlatformWindowEvent) -> Void) -> PlatformObservation { PlatformBlockObservation {} }
        func competingWindow(excluding window: AnyObject?) -> PlatformWindow? { nil }
        func relaunchAfterExit() throws {}
        func systemColor(_ color: PlatformSystemColor, appearance: PlatformAppearance) -> PlatformColor { PlatformColor(red: 0, green: 0, blue: 0) }
    }

    private final class Application: DesktopApplication, PlatformApplication {
        var loop: () -> Void = {}
        override func runLoop() { loop() }
        func activate(ignoringOtherApps: Bool) {}
        func activateCooperatively() {}
        func requestUserAttention(_ request: PlatformAttentionRequest) -> Int { 0 }
        func keepDisplayAwake(reason: String) -> PlatformObservation? { nil }
    }

    private final class Services: PlatformServicing {
        let base: PlatformServicing
        let application: PlatformApplication
        init(_ base: PlatformServicing, _ application: PlatformApplication) { (self.base, self.application) = (base, application) }
        var workspace: PlatformWorkspace { base.workspace }
        var accessibility: PlatformAccessibility { base.accessibility }
        var pasteboard: PlatformPasteboard { base.pasteboard }
        var screens: PlatformScreens { base.screens }
        var cursor: PlatformCursor { base.cursor }
        var haptics: PlatformHaptics { base.haptics }
        var sounds: PlatformSounds { base.sounds }
        var notifications: PlatformNotifications { base.notifications }
        var filePanels: PlatformFilePanels { base.filePanels }
        var sharing: PlatformSharing { base.sharing }
        var mediaControls: PlatformMediaControls { base.mediaControls }
        var capturePermissions: PlatformCapturePermissions { base.capturePermissions }
        var location: PlatformLocation { base.location }
        var userVerification: PlatformUserVerification { base.userVerification }
        var input: PlatformInput { base.input }
        var glass: PlatformGlassFactory { base.glass }
        var formulaFonts: PlatformFormulaFonts { base.formulaFonts }
        var compositor: PlatformCompositor { base.compositor }
        func pasteboard(named name: String) -> PlatformPasteboard { base.pasteboard(named: name) }
    }

    func testTheWindowsOfTheAppAreKnownToThePlatform() {
        let previous = Platform.current, host = Host()
        let app = Application(host: host, center: NotificationCenter(), eventPrefix: "Test")
        Platform.install(Services(Platform.headless(), app))
        defer { Platform.install(previous) }
        app.loop = { [unowned app] in
            app.update(active: true, hidden: false)
            let main = PortableWindow(size: CGSize(width: 400, height: 300)), chat = PortableWindow(size: CGSize(width: 200, height: 100))
            main.makeKeyAndOrderFront(nil)
            let watch = PlatformWindowWatch([.focus, .occlusion, .close]) { [unowned main] in self.log.append("\($0) \(app.windowState(main).isKey)") }
            watch.watch(main)
            XCTAssertTrue(watch.state.isKey && watch.state.isVisible && watch.state.isOrderedIn)

            chat.setFrame(CGRect(x: 50, y: 50, width: 200, height: 100), display: true)
            chat.makeKeyAndOrderFront(nil)
            XCTAssertTrue(app.keyWindow === chat && !main.isKeyWindow)
            XCTAssertTrue(app.windowHit(at: CGPoint(x: 60, y: 60))?.window === chat)
            XCTAssertEqual(self.log, ["focus false"])

            chat.close()
            XCTAssertTrue(app.keyWindow === main && main.isKeyWindow)
            XCTAssertFalse(app.windowState(chat).isVisible)
            XCTAssertEqual(self.log, ["focus false", "focus true"])

            main.close()
            XCTAssertEqual(self.log.dropFirst(2).first, "close true")
            XCTAssertFalse(watch.state.isVisible)
            XCTAssertNil(app.keyWindow)
        }
        app.run()
    }

    private var log: [String] = []
}
#endif
