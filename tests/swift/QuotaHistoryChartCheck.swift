// Appended to the production chart source by test_quota_history.py.
private final class ChartSelection: ObservableObject {
    @Published var span: QuotaHistorySpan
    init(_ span: QuotaHistorySpan) { self.span = span }
}

private struct ChartCheckRoot: View {
    @ObservedObject var selection: ChartSelection
    let points: [QuotaHistoryPoint]
    let end: Date

    var body: some View {
        let start = end.addingTimeInterval(-Double(selection.span.rawValue * 3600))
        let projection = QuotaHistoryProjection(points: points.filter {
            $0.timestamp >= Int(start.timeIntervalSince1970)
        }, tool: .codex)
        QuotaHistoryChart(projection: projection, start: start, end: end,
                          span: selection.span, colors: ["周": Theme.codex])
            .padding(16)
            .frame(width: 640, height: 290)
            .background(Theme.bg)
            .environment(\.colorScheme, .dark)
    }
}

private enum Fmt {
    static func human(_ value: Int) -> String { String(value) }
}

@main
struct QuotaHistoryChartCheck {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let points = [
            QuotaHistoryPoint(timestamp: 1_800_000_000 - 7200, codexWeekRemaining: 5),
            QuotaHistoryPoint(timestamp: 1_800_000_000 - 30, codexWeekRemaining: 74),
        ]
        let selection = ChartSelection(.day)
        let (window, host) = makeHost(selection, points: points, end: end)
        _ = try renderedPixels(host)
        // Reproduce a transaction inherited from surrounding animated UI.
        withAnimation(.easeInOut(duration: 0.35)) { selection.span = .hour }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        let switching = bluePixels(snapshot(host))
        guard switching.contains(true) else {
            throw NSError(domain: "Switching quota chart did not render", code: 1)
        }

        let (freshWindow, freshHost) = makeHost(ChartSelection(.hour), points: points, end: end)
        let fresh = try renderedPixels(freshHost)
        guard let lastQuotaPixel = fresh.lastIndex(of: true) else {
            throw NSError(domain: "Fresh quota chart did not render", code: 1)
        }
        let width = 610
        let belowSelectedQuota = min((lastQuotaPixel / width + 6) * width,
                                     switching.count)
        let stalePixels = switching[belowSelectedQuota...].filter { $0 }.count
        withExtendedLifetime((window, freshWindow)) {}
        guard stalePixels <= 2 else {
            throw NSError(domain: "Old 5% quota curve appeared in a 1h selection containing only 74%: \(stalePixels) stale pixels",
                          code: 1)
        }
        InputCheck.run()
        print("quota chart range switch checks passed")
    }

    @MainActor private static func makeHost(
        _ selection: ChartSelection, points: [QuotaHistoryPoint], end: Date
    ) -> (NSWindow, NSHostingView<ChartCheckRoot>) {
        let host = NSHostingView(rootView: ChartCheckRoot(selection: selection, points: points, end: end))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 290),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        return (window, host)
    }

    @MainActor private static func renderedPixels(
        _ host: NSHostingView<ChartCheckRoot>
    ) throws -> [Bool] {
        // The first offscreen layout can schedule the chart's first draw.
        // Prime it and wait for actual pixels rather than sleeping before layout.
        let deadline = Date(timeIntervalSinceNow: 3)
        repeat {
            let pixels = bluePixels(snapshot(host))
            if pixels.contains(true) { return pixels }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        } while Date() < deadline
        throw NSError(domain: "Quota chart did not render", code: 1)
    }

    @MainActor private static func snapshot(_ host: NSHostingView<ChartCheckRoot>) -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private static func bluePixels(_ bitmap: NSBitmapImageRep) -> [Bool] {
        var pixels: [Bool] = []
        let scaleX = Double(bitmap.pixelsWide) / 640
        let scaleY = Double(bitmap.pixelsHigh) / 290
        for y in 30..<270 {
            for x in 20..<630 {
                let color = bitmap.colorAt(x: Int(Double(x) * scaleX),
                                           y: Int(Double(y) * scaleY))!.usingColorSpace(.deviceRGB)!
                pixels.append(color.blueComponent - color.redComponent > 0.2
                    && color.blueComponent - color.greenComponent > 0.15)
            }
        }
        return pixels
    }
}
