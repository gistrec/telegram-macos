import Foundation

public enum PlatformWindowChange { case opened, shown, hidden, focused, closing, changed }

public protocol PlatformTrackedWindow: PlatformNamedWindow, PlatformWindow {
    var isOrderedIn: Bool { get }
    var isKeyWindow: Bool { get set }
    var ignoresMouseEvents: Bool { get }
}

public protocol PlatformWindowTracking: AnyObject {
    func track(_ window: PlatformTrackedWindow, _ change: PlatformWindowChange)
}

public extension PlatformApplication {
    func track(_ window: PlatformTrackedWindow, _ change: PlatformWindowChange) {
        (self as? PlatformWindowTracking)?.track(window, change)
    }
}

final class DesktopWindows {
    struct Surroundings {
        let isActive: Bool
        let isVisible: Bool
        let isMinimized: Bool
    }

    private final class Record {
        weak var window: PlatformTrackedWindow?
        let observers = PlatformWindowObservers()
        var state = PlatformWindowState()
        var scale: CGFloat = 1
        var isClosing = false

        init(_ window: PlatformTrackedWindow) { self.window = window }
    }

    private let surroundings: () -> Surroundings
    private var records: [Record] = []
    private weak var focused: PlatformTrackedWindow?

    init(_ surroundings: @escaping () -> Surroundings) { self.surroundings = surroundings }

    var all: [PlatformTrackedWindow] { records.compactMap(\.window) }
    private var shown: [PlatformTrackedWindow] { all.filter(\.isOrderedIn) }
    private var focusOwner: PlatformTrackedWindow? {
        if let focused, focused.isOrderedIn, focused.isKeyWindow { return focused }
        return shown.first(where: \.isKeyWindow)
    }

    var key: PlatformTrackedWindow? {
        let around = surroundings()
        return around.isActive && !around.isMinimized ? focusOwner : nil
    }

    func track(_ window: PlatformTrackedWindow, _ change: PlatformWindowChange) {
        let record = record(of: window)
        switch change {
        case .opened, .changed: break
        case .shown: raise(record)
        case .hidden: passFocus(from: window)
        case .focused: focus(window)
        case .closing: record.isClosing = true
        }
        refresh()
    }

    func refresh() {
        for record in records { deliver(record) }
    }

    func state(of window: PlatformTrackedWindow) -> PlatformWindowState {
        guard window.isOrderedIn else { return PlatformWindowState(canBecomeMain: window.canBecomeKey) }
        let around = surroundings()
        return PlatformWindowState(isKey: around.isActive && !around.isMinimized && focusOwner === window,
                                   isVisible: around.isVisible, isMinimized: around.isMinimized,
                                   isOrderedIn: true, canBecomeMain: window.canBecomeKey)
    }

    func observe(_ window: PlatformTrackedWindow, _ events: [PlatformWindowEvent], _ handler: @escaping (PlatformWindowEvent) -> Void) -> PlatformObservation {
        let record = record(of: window)
        deliver(record)
        return record.observers.add(events, handler)
    }

    func hit(at point: CGPoint, below number: Int = 0) -> PlatformTrackedWindow? {
        let around = surroundings()
        guard around.isVisible, !around.isMinimized else { return nil }
        var candidates = all[...]
        if number != 0 {
            guard let index = candidates.firstIndex(where: { $0.windowNumber == number }) else { return nil }
            candidates = candidates[(index + 1)...]
        }
        return candidates.first { $0.isOrderedIn && !$0.ignoresMouseEvents && $0.frame.normalized.covers(point) }
    }

    func above(_ window: PlatformWindow) -> [PlatformTrackedWindow] {
        let windows = all
        guard let index = windows.firstIndex(where: { $0 === window }) else { return [] }
        return windows[..<index].filter(\.isOrderedIn)
    }

    private func record(of window: PlatformTrackedWindow) -> Record {
        records.removeAll { $0.window == nil }
        if let record = records.first(where: { $0.window === window }) { return record }
        let record = Record(window)
        records.append(record)
        (record.state, record.scale) = (state(of: window), window.backingScaleFactor)
        return record
    }

    private func raise(_ record: Record) {
        records.removeAll { $0 === record }
        records.insert(record, at: 0)
    }

    private func focus(_ window: PlatformTrackedWindow) {
        focused = window
        for other in all where other !== window && other.isKeyWindow { other.isKeyWindow = false }
    }

    private func passFocus(from window: PlatformTrackedWindow) {
        guard focused == nil || focused === window else { return }
        focused = nil
        guard focusOwner == nil, let next = shown.first(where: \.canBecomeKey) else { return }
        next.isKeyWindow = true
        focus(next)
    }

    private func deliver(_ record: Record) {
        record.observers.deliver {
            if record.isClosing {
                record.isClosing = false
                return [.close]
            }
            guard let window = record.window else { return nil }
            let now = state(of: window), scale = window.backingScaleFactor
            guard now != record.state || scale != record.scale else { return nil }
            defer { (record.state, record.scale) = (now, scale) }
            return now.events(since: record.state) + (scale == record.scale ? [] : [.scale])
        }
    }
}
