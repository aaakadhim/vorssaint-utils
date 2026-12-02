// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if VORSSAINT_DEVELOPMENT
import AppKit
import QuartzCore

/// Independent landmarks from two filmed closes, registered to the 45 pt
/// menu bar. Measure only our own rendered pixels, placed by WindowServer's
/// window rect, not the layout/model path which is being tested.
struct NotchPillContourProbe {
    let reference: CGRect // x relative to display centre, y down from its top
    private let screen: CGRect
    private let micExtra: CGFloat
    private let pointed: Bool
    private let live: LiveReference?
    private var lastBounds: CGRect?
    private var lastChordError: CGFloat = .infinity
    private var approachSamples = 0
    private var unionError: CGFloat = 0
    private var uncovered: CGFloat = 0
    private var lastLiveError: CGFloat = .infinity

    init(screen: CGRect, cameraX: CGFloat, microphone: Bool, pointed: Bool, live: LiveReference? = nil) {
        self.screen = screen
        self.pointed = pointed
        self.live = live
        micExtra = microphone ? 7 : 0
        let width: CGFloat = pointed ? 65.5 : 58
        reference = CGRect(x: cameraX - screen.midX - width / 2, y: pointed ? 7.2 : 8.9,
                           width: width + micExtra, height: pointed ? 35.55 : 30.6)
    }

    private typealias Span = ClosedRange<CGFloat>
    private static let rows: [(depth: CGFloat, share: CGFloat)] = [
        (0.05, 0.69), (0.10, 0.79), (0.20, 0.90), (0.35, 0.98), (0.50, 1),
        (0.65, 0.98), (0.80, 0.90), (0.90, 0.79), (0.95, 0.69)
    ]

    private func referenceSpan(at depth: CGFloat, measuredShare: CGFloat? = nil) -> Span? {
        guard (0...1).contains(depth) else { return nil }
        let radius = reference.height / 2, dy = (2 * depth - 1) * radius
        let width = measuredShare.map { (reference.width - micExtra) * $0 + micExtra }
            ?? (reference.width - 2 * (radius - sqrt(max(0, radius * radius - dy * dy))))
        return (reference.midX - width / 2)...(reference.midX + width / 2)
    }

    mutating func sample(_ panel: NSPanel) {
        guard let view = panel.contentView, let layer = view.layer?.presentation(),
              let display = NSScreen.screens.first(where: { $0.frame == screen }),
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber))
                            as? [[String: Any]])?.first,
              let dict = info[kCGWindowBounds as String] as? NSDictionary, let server = CGRect(dictionaryRepresentation: dict)
        else { return }
        let region = reference.insetBy(dx: -20, dy: -10).integral, scale = max(2, panel.backingScaleFactor)
        let width = Int(region.width * scale), height = Int(region.height * scale)
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let quartz = CGDisplayBounds(display.notchDisplayID)
        let localX = quartz.midX + region.minX - server.minX
        let fromTop = quartz.minY + region.minY - server.minY
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -localX, y: -(view.isFlipped ? fromTop : server.height - fromTop - region.height))
        layer.render(in: bitmap)
        var rows = [Span?](repeating: nil, count: height), bounds = CGRect.null
        for y in 0..<height {
            let offset = (view.isFlipped ? height - 1 - y : y) * width * 4
            var first = width, last = -1
            for x in 0..<width where data[offset + 4 * x + 3] >= 128 { first = min(first, x); last = x }
            if last < first { continue }
            let left = region.minX + CGFloat(first) / scale, right = region.minX + CGFloat(last + 1) / scale
            rows[y] = left...right
            bounds = bounds.union(CGRect(x: left, y: region.minY + CGFloat(y) / scale, width: right - left, height: 1 / scale))
        }
        guard !bounds.isNull else { return } // The fitted transparent button isn't paint.
        func span(_ y: CGFloat) -> Span? {
            let row = (y - region.minY) * scale - 0.5, index = Int(floor(row)), t = row - floor(row)
            guard rows.indices.contains(index), rows.indices.contains(index + 1) else { return nil }
            guard let a = rows[index], let b = rows[index + 1] else { return t < 0.5 ? rows[index] : rows[index + 1] }
            return (a.lowerBound + t * (b.lowerBound - a.lowerBound))...(a.upperBound + t * (b.upperBound - a.upperBound))
        }
        lastBounds = bounds
        lastChordError = 0
        for (depth, share) in Self.rows {
            let y = reference.minY + depth * reference.height
            guard let actual = span(y), let native = referenceSpan(at: depth, measuredShare: pointed ? nil : share)
            else { lastChordError = .infinity; break }
            lastChordError = max(lastChordError, abs(actual.lowerBound - native.lowerBound), abs(actual.upperBound - native.upperBound))
        }
        if let live {
            lastLiveError = max(abs(bounds.minX - live.bounds.minX), abs(bounds.maxX - live.bounds.maxX),
                                abs(bounds.minY - live.bounds.minY), abs(bounds.maxY - live.bounds.maxY))
            for (y, measured) in live.chords {
                guard let actual = span(y) else { lastLiveError = .infinity; break }
                lastLiveError = max(lastLiveError, abs(actual.lowerBound - measured.lowerBound), abs(actual.upperBound - measured.upperBound))
            }
        }
        // The film's lower lip appears while the combined silhouette is
        // still ~20–26% wider than native. Inspect the union, not just its box.
        if (1.14...1.35).contains(bounds.width / reference.width) {
            approachSamples += 1
            let both = bounds.union(reference)
            func unionSpan(_ y: CGFloat) -> Span? {
                let app = span(y), native = referenceSpan(at: (y - reference.minY) / reference.height)
                guard let app, let native else { return app ?? native }
                return min(app.lowerBound, native.lowerBound)...max(app.upperBound, native.upperBound)
            }
            if let top = unionSpan(both.minY + 0.1 * both.height), let bottom = unionSpan(both.maxY - 0.1 * both.height) {
                unionError = max(unionError, abs(top.lowerBound - bottom.lowerBound), abs(top.upperBound - bottom.upperBound))
            } else { unionError = .infinity }
            uncovered = max(uncovered, bounds.minY - reference.minY, reference.maxY - bounds.maxY)
            for (depth, share) in Self.rows {
                guard let app = span(reference.minY + depth * reference.height),
                      let native = referenceSpan(at: depth, measuredShare: pointed ? nil : share)
                else { uncovered = .infinity; break }
                uncovered = max(uncovered, app.lowerBound - native.lowerBound, native.upperBound - app.upperBound)
            }
        }
    }

    var failures: [String] {
        guard let b = lastBounds else { return ["no screen-registered painted pixels before the handoff"] }
        var result: [String] = []
        if max(abs(b.minX - reference.minX), abs(b.maxX - reference.maxX),
               abs(b.minY - reference.minY), abs(b.maxY - reference.maxY)) > 1 {
            result.append("painted edges \(b) differ from the optical plate \(reference)")
        }
        if max(abs(b.midX - reference.midX), abs(b.midY - reference.midY)) > 0.6 {
            result.append("painted centre misses the registered centre: \(b) vs \(reference)")
        }
        if lastChordError > 1.5 { result.append("painted endcaps miss the reference chords by \(lastChordError) pt") }
        if live != nil, lastLiveError > 1.5 { result.append("painted plate differs from the native hit contour by \(lastLiveError) pt") }
        if approachSamples == 0 || uncovered > 1 || unionError > 1.5 {
            result.append("late union has an uncovered/lopsided lip: \(uncovered)/\(unionError) pt (\(approachSamples) samples)")
        }
        return result
    }

    var report: String {
        guard let b = lastBounds else { return "no painted samples" }
        let liveReport = live == nil ? "" : String(format: "; max deviation from live AX hit samples %.2f pt", Double(lastLiveError))
        return String(format: "raster x %.1f...%.1f, depth %.1f...%.1f; cap error %.2f pt, approach asymmetry %.2f pt (%d samples)",
                      Double(b.minX + screen.midX), Double(b.maxX + screen.midX), Double(b.minY), Double(b.maxY),
                      Double(lastChordError), Double(unionError), approachSamples) + liveReport
    }

    struct LiveReference {
        let bounds: CGRect
        let chords: [(CGFloat, ClosedRange<CGFloat>)]
        let pointed: Bool

        /// Explicit probe only. No screen pixels, text, synthetic pointer
        /// movement or permission request; only membership of the system
        /// element at the camera, with bounded searches at its boundary.
        init?(screen: NSScreen) {
            guard AXIsProcessTrusted(), let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
            else { return nil }
            let app = AXUIElementCreateApplication(agent.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.12)
            let display = CGDisplayBounds(screen.notchDisplayID)
            let x = (left.maxX + right.minX) / 2 - screen.frame.midX, y = screen.safeAreaInsets.top / 2
            func element(_ dx: CGFloat, _ top: CGFloat) -> AXUIElement? {
                var hit: AXUIElement?
                return AXUIElementCopyElementAtPosition(app, Float(display.midX + dx), Float(display.minY + top), &hit) == .success ? hit : nil
            }
            guard let anchor = element(x, y) else { return nil }
            func inside(_ dx: CGFloat, _ top: CGFloat) -> Bool { element(dx, top).map { CFEqual($0, anchor) } == true }
            // AX quantizes this hit region to integral display points. The
            // first rejected point is not a painted edge, and asking about a
            // fractional row near an endcap can address a different pixel row.
            func lastHit(from start: CGFloat, outside: CGFloat, _ contains: (CGFloat) -> Bool) -> CGFloat? {
                var a = Int(start.rounded()), b = Int(outside.rounded())
                guard contains(CGFloat(a)), !contains(CGFloat(b)) else { return nil }
                while abs(a - b) > 1 {
                    let mid = (a + b) / 2
                    if contains(CGFloat(mid)) { a = mid } else { b = mid }
                }
                return CGFloat(a)
            }
            let reach = 2 * (right.minX - left.maxX)
            func chord(_ top: CGFloat) -> ClosedRange<CGFloat>? {
                guard let lo = lastHit(from: x, outside: x - reach, { inside($0, top) }),
                      let hi = lastHit(from: x, outside: x + reach, { inside($0, top) }) else { return nil }
                return lo...hi
            }
            guard let top = lastHit(from: y, outside: 0, { inside(x, $0) }),
                  let bottom = lastHit(from: y, outside: screen.safeAreaInsets.top * 1.5, { inside(x, $0) }),
                  let middle = chord(((top + bottom) / 2).rounded()) else { return nil }
            bounds = CGRect(x: middle.lowerBound, y: top, width: middle.upperBound - middle.lowerBound, height: bottom - top)
            let mouse = CGPoint(x: NSEvent.mouseLocation.x - screen.frame.midX, y: screen.frame.maxY - NSEvent.mouseLocation.y)
            pointed = bounds.contains(mouse) && inside(mouse.x, mouse.y)
            var readings: [(CGFloat, ClosedRange<CGFloat>)] = []
            for depth: CGFloat in [0.1, 0.2, 0.35, 0.5, 0.65, 0.8, 0.9] {
                let row = (top + (bottom - top) * depth).rounded()
                guard let interval = chord(row) else { return nil }
                readings.append((row, interval))
            }
            chords = readings
        }
    }
}
#endif
