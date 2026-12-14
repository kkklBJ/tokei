import Foundation

@main struct QuotaNavigationCheck {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 86400.0
        let live = QuotaViewport()
        let zoomed = live.transformed(scale: 2, anchor: 0.25, now: now)
        let originalFocus = live.bounds(now: now).lowerBound.addingTimeInterval(day * 0.25)
        precondition(zoomed.duration == day / 2)
        precondition(zoomed.bounds(now: now).lowerBound.addingTimeInterval(day / 8) == originalFocus)
        let past = live.transformed(shift: -7, now: now)
        precondition(past.bounds(now: now).upperBound == now.addingTimeInterval(-7 * day))
        precondition(past.bounds(now: now.addingTimeInterval(60)) == past.bounds(now: now))
        precondition(past.transformed(shift: 20, now: now).end == nil)
        precondition(live.transformed(shift: -1000, now: now).bounds(now: now).lowerBound == now.addingTimeInterval(-30 * day))
        precondition(live.transformed(scale: 1e-6, now: now).duration == 30 * day)
        precondition(live.transformed(scale: 1e6, now: now).duration == 3600)
        precondition(live.transformed(scale: .nan, now: now) == live)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let active = dir.appendingPathComponent("quota_history.json")
        let archive = dir.appendingPathComponent("quota_history_archive.json")
        let store = QuotaHistoryStore(fileURL: active, archiveURL: archive)
        for index in 0...36 {
            store.record(QuotaCapture(codexWeekRemaining: Double(index), claudeModelTotals: [:], codexModelTotals: [:]),
                         at: now.addingTimeInterval(Double(index - 36) * day))
        }
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: active, archiveURL: archive)
        let range = reloaded.chartPoints(from: now.addingTimeInterval(-30 * day), through: now)
        precondition(range.count == 31 && reloaded.points.count == 8)
        precondition(range.map(\.codexWeekRemaining) == (6...36).map { Double($0) })
        let earlier = reloaded.chartPoints(from: past.bounds(now: now).lowerBound, through: past.bounds(now: now).upperBound)
        precondition(earlier.map(\.codexWeekRemaining) == [28, 29])
        let series = QuotaHistoryProjection(points: range, tool: .codex)
        precondition(Set(series.lineData.map(\.segment)).count == 31)
        precondition(series.gaps.count == 30, "Each missing day has one visual connector")
        let sparse = QuotaHistoryProjection(points: [0, 1, 31, 32, 240].map {
            QuotaHistoryPoint(timestamp: $0 * 60, codexWeekRemaining: 74)
        }, tool: .codex)
        precondition(sparse.gaps.count == 2 && sparse.hoverSamples.count == 5)
        precondition(sparse.changeEvents.isEmpty && sparse.gaps.first?.from.timestamp == Date(timeIntervalSince1970: 60))
        precondition(sparse.gaps.first?.to.timestamp == Date(timeIntervalSince1970: 1860))
        print("quota navigation checks passed")
    }
}
