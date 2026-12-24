import Foundation
import PlatformServices

public protocol LinuxWindowWatchHost: LinuxApplicationHost {
    func windowWatch(for window: AnyObject) -> LinuxWindowWatch?
}

public extension LinuxWindowWatchHost {
    func windowState(_ window: AnyObject) -> PlatformWindowState {
        windowWatch(for: window)?.state ?? PlatformWindowState()
    }

    func observeWindow(_ window: AnyObject, events: [PlatformWindowEvent], handler: @escaping (PlatformWindowEvent) -> Void) -> PlatformObservation {
        windowWatch(for: window)?.observe(events, handler) ?? PlatformBlockObservation {}
    }
}

public final class LinuxWindowWatch {
    public struct Snapshot: Equatable {
        public let focused: Bool
        public let mapped: Bool
        public let minimized: Bool
        public let occluded: Bool
        public let scale: Double
        public let state: PlatformWindowState

        public init(focused: Bool, mapped: Bool, minimized: Bool = false, occluded: Bool = false, scale: Double = 1.0) {
            let validScale = scale.isFinite && scale > 0 ? scale : 1.0
            self.focused = focused
            self.mapped = mapped
            self.minimized = minimized
            self.occluded = occluded
            self.scale = validScale
            state = PlatformWindowState(
                isKey: focused && mapped && !minimized,
                isVisible: mapped && !minimized && !occluded,
                isMinimized: minimized,
                isOrderedIn: mapped
            )
        }
    }

    public enum LifecycleEvent: Equatable {
        case focus(Bool)
        case map(focused: Bool)
        case unmap
        case minimize(Bool, focused: Bool)
        case occlude(Bool)
        case scale(Double)
        case close
    }

    private var current: Snapshot
    private var pending: Snapshot?
    private let observers = PlatformWindowObservers()
    private var native: PlatformObservation?

    public init(_ initial: Snapshot = Snapshot(focused: false, mapped: false), detach: (() -> Void)? = nil) {
        current = initial
        if let detach {
            native = PlatformBlockObservation(detach)
        }
    }

    deinit {
        native?.cancel()
        native = nil
    }

    public var state: PlatformWindowState {
        observers.isClosed ? PlatformWindowState() : current.state
    }

    public var scale: Double {
        current.scale
    }

    public func observe(_ events: [PlatformWindowEvent], _ handler: @escaping (PlatformWindowEvent) -> Void) -> PlatformObservation {
        observers.add(events, handler)
    }

    public func update(_ snapshot: Snapshot) {
        guard !observers.isClosed else { return }
        pending = snapshot
        observers.deliver(advance)
    }

    public func apply(_ event: LifecycleEvent) {
        guard !observers.isClosed else { return }
        let base = pending ?? current
        switch event {
        case let .focus(isFocused):
            update(Snapshot(focused: isFocused, mapped: base.mapped, minimized: base.minimized, occluded: base.occluded, scale: base.scale))
        case let .map(focused):
            update(Snapshot(focused: focused, mapped: true, minimized: false, occluded: base.occluded, scale: base.scale))
        case .unmap:
            update(Snapshot(focused: false, mapped: false, minimized: base.minimized, occluded: base.occluded, scale: base.scale))
        case let .minimize(minimized, focused):
            update(Snapshot(focused: minimized ? false : focused, mapped: base.mapped, minimized: minimized, occluded: base.occluded, scale: base.scale))
        case let .occlude(occluded):
            update(Snapshot(focused: base.focused, mapped: base.mapped, minimized: base.minimized, occluded: occluded, scale: base.scale))
        case let .scale(scale):
            guard scale.isFinite && scale > 0 else { return }
            update(Snapshot(focused: base.focused, mapped: base.mapped, minimized: base.minimized, occluded: base.occluded, scale: scale))
        case .close:
            close()
        }
    }

    public func close() {
        guard !observers.isClosed else { return }
        observers.close()
        pending = nil
        native?.cancel()
        native = nil
        observers.deliver(advance)
    }

    private func advance() -> [PlatformWindowEvent]? {
        while let next = pending {
            pending = nil
            let previous = current
            guard next != previous else { continue }
            current = next
            return next.state.events(since: previous.state) + (previous.scale == next.scale ? [] : [.scale])
        }
        return nil
    }
}
