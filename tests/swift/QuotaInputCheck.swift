// Appended to the chart check. Route only synthetic local events in a real NSPopover.
private final class ProbeEvent: NSEvent {
    var kind: NSEvent.EventType = .magnify
    weak var owner: NSWindow?
    var pos = CGPoint.zero
    override var window: NSWindow? { owner }
    override var windowNumber: Int { owner!.windowNumber }
    override var type: NSEvent.EventType { kind }
    override var locationInWindow: NSPoint { pos }
    var scale: CGFloat = 0.5
    var dx: CGFloat = 88
    var dy: CGFloat = 0
    var clicks = 1
    override var clickCount: Int { clicks }
    override var magnification: CGFloat { scale }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { dy }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var phase: NSEvent.Phase { .changed }
}
// An unconsumed synthetic wheel event has no backing CGEvent. Check the
// outside-plot return value directly instead of forwarding it to AppKit.
private extension QuotaInputRegion.Region {
    func consumesProbe(_ event: NSEvent) -> Bool { handle(event) }
}
private enum InputCheck {
    @MainActor static func run() {
        let app = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -2000,y: -2000,width: 640,height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        let now = Date()
        var current = QuotaViewport()
        let binding = Binding(get: { current }, set: { current = $0 })
        let series = QuotaHistoryProjection(points: [
            QuotaHistoryPoint(timestamp: Int(now.timeIntervalSince1970) - 2000, codexWeekRemaining: 70),
            QuotaHistoryPoint(timestamp: Int(now.timeIntervalSince1970) - 60, codexWeekRemaining: 60)
        ], tool: .codex)
        precondition(series.gaps.count == 1)
        let chart = QuotaHistoryChart(projection: series, start: now.addingTimeInterval(-86400),
                                      end: now, span: .day, navigation: binding, referenceTime: now, colors: ["周": Theme.codex])
            .frame(width: 560, height: 200)
        let host = NSHostingView(rootView: ScrollView { chart; Color.gray.frame(height: 450) })
        let anchor = NSView(frame: NSRect(x: 0,y: 0,width: 80,height: 40))
        window.contentView = anchor
        window.orderFrontRegardless()
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        let vc = NSViewController()
        vc.view = host
        popover.contentViewController = vc
        popover.contentSize = CGSize(width: 640, height: 400)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        host.window?.alphaValue = 0
        host.layoutSubtreeIfNeeded()
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.12)) }
        settle()
        let probe = ProbeEvent()
        guard let panel = host.window, panel !== window else { exit(3) }
        probe.owner = panel
        probe.pos = host.convert(CGPoint(x: 320, y: host.isFlipped ? 100 : 300), to: nil)
        func findRegion(_ v: NSView) -> QuotaInputRegion.Region? {
            if let r = v as? QuotaInputRegion.Region { return r }
            for child in v.subviews { if let r = findRegion(child) { return r } }
            return nil
        }
        guard let region = findRegion(host) else { exit(4) }
        precondition(region.bounds.width < 560 && region.bounds.width > 400)
        probe.pos = region.convert(CGPoint(x: region.bounds.midX, y: region.bounds.midY), to: nil)
        region.pointer?.fraction = 0.25
        defer { popover.close(); window.orderOut(nil) }
        print("before", current)
        probe.kind = .scrollWheel
        app.sendEvent(probe); settle()
        let panned = current.end != nil
        print("pan", current)
        guard panned else { exit(1) }
        probe.kind = .magnify
        app.sendEvent(probe); settle()
        print("zoom",current)
        precondition(current.duration < 86400)
        let zoomed = current
        let beforeZoom = now.addingTimeInterval(-86400 * 88 / region.bounds.width)
        let zoomCenter = beforeZoom.addingTimeInterval(-86400 * 0.75)
        precondition(abs(zoomed.bounds(now: now).lowerBound.addingTimeInterval(zoomed.duration * 0.25).timeIntervalSince(zoomCenter)) < 1)
        probe.kind = .scrollWheel
        probe.dy = 25
        app.sendEvent(probe); settle()
        precondition(current == zoomed, "scroll noise during pinch moved the chart")
        probe.dy = 0
        probe.kind = .magnify
        region.pointer?.fraction = 0.8
        probe.pos.x += 120
        probe.scale = -0.1
        app.sendEvent(probe); settle()
        precondition(current.duration > zoomed.duration)
        let newCenter = current.bounds(now: now).lowerBound.addingTimeInterval(current.duration * 0.25)
        precondition(abs(newCenter.timeIntervalSince(zoomCenter)) < 1, "pinch changed anchor")
        probe.pos.x -= 120
        let fixed = current
        probe.kind = .scrollWheel
        probe.dy = 200
        app.sendEvent(probe); settle()
        precondition(current == fixed)
        probe.dy = 0
        let inside = probe.pos
        probe.pos = host.convert(CGPoint(x: 320, y: host.isFlipped ? 300 : 100), to: nil)
        precondition(!region.consumesProbe(probe))
        precondition(current == fixed)
        probe.pos = inside
        probe.kind = .leftMouseDown
        app.sendEvent(probe)
        probe.kind = .leftMouseDragged
        probe.pos.x += 60
        app.sendEvent(probe)
        probe.kind = .leftMouseUp
        app.sendEvent(probe); settle()
        precondition(current.bounds(now: now).upperBound < fixed.bounds(now: now).upperBound)
        probe.clicks = 2
        probe.kind = .leftMouseDown
        app.sendEvent(probe); settle()
        precondition(current == QuotaViewport())
        print("popover input checks passed")
    }
}
