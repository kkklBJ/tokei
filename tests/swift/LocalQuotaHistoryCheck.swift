import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct LocalQuotaHistoryCheck {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-history-\(UUID().uuidString)")
        let fileURL = directory.appendingPathComponent("quota_history.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let store = QuotaHistoryStore(fileURL: fileURL)
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 82,
                claudeWeekRemaining: 61,
                claudeFableWeekRemaining: 17,
                codexWeekRemaining: 49,
                codexWeekResetAt: 1_801_000_000,
                codexReadingAt: 1_800_000_000,
                claudeModelTotals: ["claude-opus": 100],
                codexModelTotals: ["gpt-5": 200]
            ),
            at: base
        )
        try expect(store.points.count == 1, "first capture should create one point")
        try expect(store.points[0].claudeActivity.isEmpty, "first capture should establish a baseline")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 80.5,
                claudeWeekRemaining: 60.5,
                claudeFableWeekRemaining: 16.5,
                codexWeekRemaining: 48.5,
                codexWeekResetAt: 1_801_000_000,
                codexReadingAt: 1_800_000_025,
                claudeModelTotals: ["claude-opus": 130],
                codexModelTotals: ["gpt-5": 225]
            ),
            at: base.addingTimeInterval(30)
        )
        try expect(store.points.count == 1, "captures in one minute should merge")
        try expect(store.points[0].claudeFiveHourRemaining == 80.5, "same-minute quota should use latest value")
        try expect(store.points[0].claudeFableWeekRemaining == 16.5, "Fable quota should use latest value")
        try expect(store.points[0].codexReadingAt == 1_800_000_025,
                   "same-minute quota metadata should follow its latest reading")
        store.record(QuotaCapture(claudeFiveHourRemaining: 80.5,
                                  codexWeekResetAt: 1_802_000_000,
                                  codexReadingAt: 1_800_000_059), at: base.addingTimeInterval(59))
        try expect(store.points[0].codexWeekResetAt == 1_801_000_000 &&
                   store.points[0].codexReadingAt == 1_800_000_025,
                   "an absent quota value must not relabel the previous reading's time or cycle")
        try expect(store.points[0].claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 30),
        ], "same-minute model delta should be recorded")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 79,
                claudeWeekRemaining: 60,
                claudeFableWeekRemaining: 16,
                codexWeekRemaining: 48,
                claudeModelTotals: ["claude-opus": 150, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 240]
            ),
            at: base.addingTimeInterval(65)
        )
        try expect(store.points.count == 2, "next minute should append a point")
        try expect(store.points[1].claudeActivity.map(\.model) == [
            "claude-opus", "claude-sonnet",
        ], "new and growing models should both be attributed")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 78,
                claudeWeekRemaining: 59,
                codexWeekRemaining: 47
            ),
            at: base.addingTimeInterval(125)
        )
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 77,
                claudeWeekRemaining: 58,
                codexWeekRemaining: 46,
                claudeModelTotals: ["claude-opus": 170, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 260]
            ),
            at: base.addingTimeInterval(185)
        )
        try expect(store.points.last?.claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 20),
        ], "a transient empty scan should not reset the activity baseline")

        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: fileURL)
        try expect(reloaded.points == store.points, "history should survive a reload")

        reloaded.record(
            QuotaCapture(
                claudeFiveHourRemaining: 100,
                claudeWeekRemaining: 100,
                claudeFableWeekRemaining: 100,
                codexWeekRemaining: 100
            ),
            at: base.addingTimeInterval(8 * 24 * 60 * 60)
        )
        try expect(reloaded.points.count == 1, "points outside retention should be pruned")

        try checkProjection()
        try checkSixHourConsumptionRate()
        let codexOnly = QuotaHistoryPoint(timestamp: 100, codexWeekRemaining: 91)
        try expect(QuotaHistoryProjection(points: [codexOnly], tool: .claude).hoverSamples.isEmpty,
                   "Codex-only samples must not count as Claude quota readings")
        try expect(QuotaHistoryProjection(points: [codexOnly], tool: .codex).hoverSamples.count == 1,
                   "Codex quota samples must remain visible")
        print("quota history store checks passed")
    }

    private static func checkSixHourConsumptionRate() throws {
        let base = 1_800_000_000
        let now = Date(timeIntervalSince1970: Double(base + 6 * 3600))
        func points(cached: Bool = false) -> [QuotaHistoryPoint] {
            (0...360).map { minute in
                let observedMinute = cached ? minute / 5 * 5 : minute
                return QuotaHistoryPoint(
                    timestamp: base + minute * 60,
                    claudeWeekRemaining: 80 - Double(observedMinute) / 60,
                    codexWeekRemaining: 81 - Double(observedMinute) / 30,
                    claudeWeekResetAt: base + 7 * 86400,
                    codexWeekResetAt: base + 7 * 86400,
                    claudeReadingAt: base + observedMinute * 60,
                    codexReadingAt: base + observedMinute * 60
                )
            }
        }
        func available(_ values: [QuotaHistoryPoint], tool: QuotaHistoryTool = .codex) throws -> Double {
            switch QuotaHistoryProjection.sixHourConsumptionRate(points: values, tool: tool, now: now) {
            case let .available(perHour, _, _, _): return perHour
            case .estimated: throw TestFailure.assertion("Expected complete coverage")
            case let .unavailable(reason): throw TestFailure.assertion("Expected a rate: \(reason)")
            }
        }
        func unavailable(_ values: [QuotaHistoryPoint], _ message: String) throws {
            switch QuotaHistoryProjection.sixHourConsumptionRate(points: values, tool: .codex, now: now) {
            case let .unavailable(reason):
                try expect(reason.contains(message), "Expected \(message), got \(reason)")
            case .available, .estimated: throw TestFailure.assertion("Unreliable readings produced a rate: \(message)")
            }
        }
        let original = points()
        try expect(abs(try available(original) - 2) < 1e-9, "12 points over six hours should be 2 points/hour")
        try expect(abs(try available(original, tool: .claude) - 1) < 1e-9,
                   "Claude should use its overall weekly window without mixing tool quotas")
        try expect(abs(try available(points(cached: true)) - 2) < 1e-9,
                   "cached 5-minute responses should not become new observations every minute")
        var ahead = original
        ahead[360].codexReadingAt = base + 21607
        try expect(abs(try available(ahead) - 2) < 1e-9, "ignore the pending reading in the current minute")
        let cache = QuotaTrendCache()
        _ = cache.analysis(points: ahead, tool: .codex, now: now)
        guard case let .available(_, _, _, latest) = cache.analysis(
            points: ahead, tool: .codex, now: now.addingTimeInterval(8)).rate,
              latest == now.addingTimeInterval(7) else {
            throw TestFailure.assertion("the reading becomes valid before the next minute")
        }
        var jittered = original
        for i in jittered.indices {
            jittered[i].codexWeekResetAt = base + 7 * 86400 + (i % 3 - 1) * 2
            jittered[i].claudeWeekResetAt = base + 7 * 86400 + (i % 3 - 1) * 2
        }
        try expect(abs(try available(jittered) - 2) < 1e-9,
                   "countdown jitter must not make the six-hour rate report a quota reset")
        try expect(abs(try available(jittered, tool: .claude) - 1) < 1e-9,
                   "both quota tools use the same reset jitter rule")
        jittered = original
        jittered[180].codexWeekResetAt = base + 7 * 86400 + 392
        try expect(abs(try available(jittered) - 2) < 1e-9,
                   "brief reset corrections do not invalidate otherwise verified six-hour observations")
        let partialEnd = Array(original.dropLast(5))
        try expect(abs(try available(partialEnd) - 2) < 1e-9,
                   "the denominator should use actual observation times, not assume six full hours")
        func estimated(_ values: [QuotaHistoryPoint], minutes: Int, drop: Double) throws {
            guard case let .estimated(rate, used, seconds) = QuotaHistoryProjection.sixHourConsumptionRate(
                points: values, tool: .codex, now: now) else { throw TestFailure.assertion("Expected partial coverage") }
            try expect(seconds == minutes * 60 && abs(used - drop) < 1e-8
                       && abs(rate - drop * 60 / Double(minutes)) < 1e-8, "only verified intervals contribute")
        }
        try estimated(Array(original.suffix(121)), minutes: 120, drop: 4)
        try estimated(original.filter { !(170...190).contains(($0.timestamp - base) / 60) },
                      minutes: 338, drop: 338.0 / 30)
        try unavailable([original.last!], "等待")
        var rebound = Array(original.suffix(4))
        for (i, value) in [80.0, 75, 79, 75].enumerated() {
            rebound[i].codexWeekRemaining = value
            if i >= 2 { rebound[i].codexWeekResetAt = base + 8 * 86400 }
        }
        try estimated(rebound, minutes: 2, drop: 5)

        var changed = original
        for i in changed.indices {
            changed[i].codexWeekRemaining = 69
        }
        try expect(try available(changed) == 0, "fresh, confirmed idle time should produce a zero rate")
        for i in changed.indices { changed[i].codexReadingAt = base }
        try unavailable(changed, "过期")

        changed = original
        for i in 180...360 { changed[i].codexWeekResetAt = base + 8 * 86400 }
        try estimated(changed, minutes: 359, drop: 359.0 / 30) // A metadata change without recovery does not prove a reset.
        for i in 180...360 { changed[i].codexWeekRemaining = 100 }
        try estimated(changed, minutes: 359, drop: 179.0 / 30)
        changed[360].codexWeekRemaining = 95
        try estimated(changed, minutes: 359, drop: 179.0 / 30 + 5)

        changed = original
        changed[179].codexWeekRemaining = 58
        changed[180].codexWeekRemaining = 100
        changed[181].codexWeekRemaining = 58
        changed[182].codexWeekRemaining = 100
        try unavailable(changed, "回跳")
        changed = original
        var beforeBoundary = original[0]
        beforeBoundary.timestamp -= 60
        beforeBoundary.codexReadingAt = beforeBoundary.timestamp
        beforeBoundary.codexWeekRemaining = 58
        try unavailable([beforeBoundary] + changed, "回跳")
        changed = original
        changed[180].codexReadingAt = changed[178].codexReadingAt
        try unavailable(changed, "时间回退")
        changed = original
        changed[180].codexReadingAt = changed[179].codexReadingAt
        try unavailable(changed, "不一致")
        changed = original
        changed[180].codexReadingAt = changed[180].timestamp + 120
        try expect(abs(try available(changed) - 2) < 1e-9, "isolated invalid sample")
        changed = original
        for i in changed.indices { changed[i].codexWeekResetAt = base + 21600 }
        try unavailable(changed, "过期")
        changed = original
        changed[180].codexWeekRemaining = .nan
        try expect(abs(try available(changed) - 2) < 1e-9, "isolated invalid sample")

        // Do not invent a physical rate limit: a confirmed large burst still counts.
        changed = original
        for i in changed.indices { changed[i].codexWeekRemaining = i == 0 ? 100 : 58 }
        try expect(abs(try available(changed) - 7) < 1e-9,
                   "42 confirmed points across six hours should be 7 points/hour, without clipping")
        changed = original
        for i in changed.indices {
            changed[i].codexReadingAt = nil
            changed[i].codexWeekResetAt = nil
        }
        try unavailable(changed, "缺少")
        let legacy = try JSONDecoder().decode(QuotaHistoryPoint.self, from: Data(
            "{\"timestamp\":1800000000,\"codexWeekRemaining\":58,\"claudeActivity\":[],\"codexActivity\":[]}".utf8))
        try expect(legacy.codexReadingAt == nil && legacy.codexWeekResetAt == nil,
                   "pre-metadata history should remain readable")
        try expect(QuotaHistoryProjection(points: [legacy], tool: .codex).latestValues["周"] == 58,
                   "rate validation must not rewrite old chart readings")
        try expect(original == points(), "rate calculation must not mutate stored quota points")

        var activityPoint = original[0]
        activityPoint.codexActivity = [
            .init(model: "Codex Auto Review", tokenDelta: 900),
            .init(model: "codex-auto-review", tokenDelta: 800),
            .init(model: "GPT-6.1 Sol", tokenDelta: 100),
        ]
        let filtered = QuotaHistoryProjection(points: [activityPoint], tool: .codex)
        try expect(filtered.activityEvents.first?.activity.map(\.model) == ["GPT-6.1 Sol"],
                   "historical free review activity should be hidden without changing paid activity")
        try expect(filtered.hoverSamples.first?.rows.first?.remaining == 81,
                   "excluding review activity must not change quota readings")
    }

    private static func checkProjection() throws {
        try expect(
            QuotaHistoryTool.claude.rawValue == "Claude Code",
            "Claude quota history should use the full product name"
        )
        let base = 1_800_000_000
        let points = [
            historyPoint(base, 80, 60, 20, activity: []),
            historyPoint(base + 60, 80, 60, 20, activity: []),
            historyPoint(base + 120, 80, 60, 20, activity: []),
            historyPoint(
                base + 180,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 300),
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 100),
                ]
            ),
            historyPoint(
                base + 240,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 200),
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 600),
                ]
            ),
            historyPoint(base + 300, 79, 59.5, 19.5, activity: []),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .claude)

        try expect(projection.latestValues["5 小时"] == 79, "projection should keep the latest value")
        try expect(projection.latestDatumIDs.count == 3, "each series should have one latest marker")
        try expect(projection.lineData.count == 12, "flat plateaus should compact to transition edges")
        try expect(projection.markerData.count == 6, "activity and latest markers should be preserved")
        try expect(projection.dropEvents.count == 3, "drops should be detected for every Claude window")
        try expect(projection.activityEvents.count == 2, "detailed model activity should remain visible")
        try expect(projection.hoverSamples.count == 6, "every sampled minute should remain hoverable")
        let nearest = projection.nearestHoverSample(
            to: Date(timeIntervalSince1970: TimeInterval(base + 250))
        )
        try expect(nearest?.timestamp.timeIntervalSince1970 == TimeInterval(base + 240),
                   "hover should find the nearest sampled minute")
        try expect(nearest?.rows.map(\.window) == ["5 小时", "周 · 全部", "周 · Fable"],
                   "hover should include every available quota window")
        try expect(nearest?.activity.map(\.model) == ["Claude Fable", "Claude Opus"],
                   "hover should retain activity for the selected minute")

        let fableMarker = projection.markerData.first {
            $0.window == "周 · Fable" && !$0.activity.isEmpty
        }
        try expect(
            fableMarker?.activity.map(\.model) == ["Claude Fable"],
            "Fable markers should only include Fable activity"
        )
    }

    private static func historyPoint(
        _ timestamp: Int,
        _ fiveHour: Double,
        _ week: Double,
        _ fable: Double,
        activity: [QuotaModelActivity]
    ) -> QuotaHistoryPoint {
        QuotaHistoryPoint(
            timestamp: timestamp,
            claudeFiveHourRemaining: fiveHour,
            claudeWeekRemaining: week,
            claudeFableWeekRemaining: fable,
            codexWeekRemaining: 50,
            claudeActivity: activity,
            codexActivity: []
        )
    }

    private static func expect(
        _ condition: @autoclosure () throws -> Bool,
        _ message: String
    ) throws {
        if try !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
