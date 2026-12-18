import CoreGraphics
import Foundation
import CStrafe

/// The narrow lifecycle seam lets permission recovery be tested without
/// installing a system event tap or requesting test-runner Accessibility.
protocol EventTapHandle: AnyObject {
    var isEnabled: Bool { get }
    func enable()
    func disable()
    func invalidate()
}

final class SystemEventTap: EventTapHandle {
    private let port: CFMachPort
    private let source: CFRunLoopSource

    var isEnabled: Bool {
        CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
    }

    static func gestures(callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer) -> (any EventTapHandle)? {
        // Gesture (29) and dock-control (30) only. Never keyboard events.
        make(options: .defaultTap, mask: strafe_tap_event_mask(), callback: callback, userInfo: userInfo)
    }

    // The optional modifier observer is passive and excludes key-down and key-up.
    static let modifierMask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
    static func modifiers(callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer) -> (any EventTapHandle)? {
        make(options: .listenOnly, mask: modifierMask, callback: callback, userInfo: userInfo)
    }

    private static func make(options: CGEventTapOptions, mask: CGEventMask, callback: CGEventTapCallBack,
                             userInfo: UnsafeMutableRawPointer) -> (any EventTapHandle)? {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: options, eventsOfInterest: mask,
            callback: callback, userInfo: userInfo
        ) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return nil
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return SystemEventTap(port: port, source: source)
    }

    private init(port: CFMachPort, source: CFRunLoopSource) {
        self.port = port
        self.source = source
    }

    func enable() { CGEvent.tapEnable(tap: port, enable: true) }
    func disable() { CGEvent.tapEnable(tap: port, enable: false) }
    func invalidate() {
        disable()
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
    }
}
