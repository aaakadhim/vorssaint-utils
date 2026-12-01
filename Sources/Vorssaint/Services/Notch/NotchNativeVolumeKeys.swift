// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Observe system-defined keys before macOS can consume them. When Vorssaint's
/// own router is active it reports only presses it actually leaves to macOS.
final class NotchNativeVolumeKeys {
    private let onPress: () -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var fallback: [Any] = []

    init(onPress: @escaping () -> Void) { self.onPress = onPress }
    deinit { stop() }

    func start() {
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard fallback.isEmpty || CGPreflightListenEventAccess() else { return }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                let monitor = Unmanaged<NotchNativeVolumeKeys>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                } else if type.rawValue == NSEvent.EventType.systemDefined.rawValue, let key = NSEvent(cgEvent: event) {
                    monitor.receive(key)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                       eventsOfInterest: CGEventMask(NSEvent.EventTypeMask.systemDefined.rawValue),
                                       callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) {
            if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
                self.tap = tap
                self.source = source
                fallback.forEach(NSEvent.removeMonitor)
                fallback.removeAll()
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                return
            }
            CFMachPortInvalidate(tap)
        }
        // Never request a permission or substitute an intercepting tap.
        // If Quartz refuses, use the system-defined events AppKit can deliver.
        guard fallback.isEmpty else { return }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined, handler: { [weak self] in self?.receive($0) }) {
            fallback.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .systemDefined, handler: { [weak self] in
            self?.receive($0); return $0
        }) { fallback.append(monitor) }
        if fallback.isEmpty { NSLog("Vorssaint: unable to observe native volume HUD keys") }
    }

    func receive(_ event: NSEvent) {
        if Self.showsHUD(for: event) { onPress() }
    }

    static func showsHUD(for event: NSEvent) -> Bool {
        guard event.type == .systemDefined,
              let press = BrightnessSupport.volumeKeyEvent(subtype: Int(event.subtype.rawValue), data1: event.data1),
              press.isKeyDown else { return false }
        return BrightnessSupport.volumeKeyFineness(
            option: event.modifierFlags.contains(.option), shift: event.modifierFlags.contains(.shift),
            commandOrControl: !event.modifierFlags.isDisjoint(with: [.command, .control])) != nil
    }

#if VORSSAINT_DEVELOPMENT
    var probeTapEnabled: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } == true }
#endif

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        fallback.forEach(NSEvent.removeMonitor)
        fallback.removeAll()
    }
}
