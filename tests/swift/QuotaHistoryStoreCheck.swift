import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct QuotaHistoryStoreCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-history-\(UUID().uuidString)")
        let fileURL = directory.appendingPathComponent("quota_history.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        try checkCodexReplay(directory: directory, base: base)
        let samples = (0...60).map { i in
            QuotaHistoryPoint(timestamp: 1_800_000_000 + i * 60, codexWeekRemaining: i == 60 ? 88 : 89)
        } + [QuotaHistoryPoint(timestamp: 1_800_003_660, codexWeekRemaining: 100),
             QuotaHistoryPoint(timestamp: 1_800_005_000, codexWeekRemaining: 98)]
        let chart = QuotaHistoryProjection(points: samples, tool: .codex)
        let trend = chart.trendLine(duration: 86400)
        try expect(chart.trendLine(duration: 3600).map(\.id) == chart.lineData.map(\.id), "hour keeps exact steps")
        try expect(trend[1].timestamp < chart.lineData[1].timestamp && trend[2].remaining == 88,
                   "compress plateau only for a small decline")
        try expect(trend[4].timestamp.timeIntervalSince(trend[3].timestamp) == 1 &&
                   trend[4].segment != trend[5].segment, "sharp reset and separate gap")
        try expect(chart.hoverSamples.count == samples.count &&
                   chart.hoverSamples[59].rows.first?.remaining == 89, "hover keeps measured values")

        let geminiURL = directory.appendingPathComponent("gemini.json")
        let gemini = QuotaHistoryStore(fileURL: geminiURL)
        let stamp = Int(base.timeIntervalSince1970)
        gemini.record(QuotaCapture(geminiWeekRemaining: 85, geminiReadingAt: stamp,
                                   geminiWeekResetAt: stamp + 7200), at: base)
        gemini.record(QuotaCapture(claudeWeekRemaining: 42, geminiFiveHourRemaining: 60, geminiFiveHourReadingAt: stamp + 5), at: base)
        gemini.record(QuotaCapture(geminiWeekRemaining: 82, geminiReadingAt: stamp + 60,
                                   geminiWeekResetAt: stamp + 7200), at: base.addingTimeInterval(60))
        gemini.flushPendingWrites()
        let saved = QuotaHistoryStore(fileURL: geminiURL)
        let chartG = QuotaHistoryProjection(points: saved.points, tool: .gemini)
        try expect(chartG.latestValues["周"] == 82 && chartG.latestValues["5 小时"] == 60 &&
                   chartG.dropEvents.first?.drop == 3 && saved.points.count == 2,
                   "Gemini windows survive same-minute merge, reload and projection")
        try expect(saved.points[0].claudeWeekRemaining == 42 && saved.points[0].geminiWeekResetAt == stamp + 7200,
                   "shared Gemini balance stays separate from Claude")
        try expect(chartG.latestReadingAt["周"] == stamp + 60 && chartG.latestReadingAt["5 小时"] == stamp + 5,
                   "same-minute merge and later weekly update preserve independent reading times")
        let sessionOnly = QuotaHistoryProjection(points: [
            QuotaHistoryPoint(timestamp: stamp, geminiFiveHourRemaining: 75, geminiFiveHourReadingAt: stamp),
            QuotaHistoryPoint(timestamp: stamp + 60, codexWeekRemaining: 40)
        ], tool: .gemini)
        try expect(sessionOnly.latestReadingAt["5 小时"] == stamp && sessionOnly.latestReadingAt["周"] == nil,
                   "a session-only snapshot is not stale just because the weekly window is missing")
        let store = QuotaHistoryStore(fileURL: fileURL)
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 82,
                claudeWeekRemaining: 61,
                claudeFableWeekRemaining: 17,
                codexWeekRemaining: 49,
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
                claudeModelTotals: ["claude-opus": 130],
                codexModelTotals: ["gpt-5": 225]
            ),
            at: base.addingTimeInterval(30)
        )
        try expect(store.points.count == 1, "captures in one minute should merge")
        try expect(store.points[0].claudeFiveHourRemaining == 80.5, "same-minute quota should use latest value")
        try expect(store.points[0].claudeFableWeekRemaining == 16.5, "Fable quota should use latest value")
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
        try checkRecovery()
        try checkDailyConsumption()
        try checkCodexDailyConsumptionIgnoresRebounds()
        print("quota history store checks passed")
    }

    private static func checkCodexReplay(directory: URL, base: Date) throws {
        let url = directory.appendingPathComponent("replay.json")
        let store = QuotaHistoryStore(fileURL: url)
        let start = Int(base.timeIntervalSince1970)
        let old = start + 86400, new = start + 604800
        func capture(_ i: Int, _ value: Double, _ reset: Int) {
            let at = start + 60 * i
            store.record(QuotaCapture(claudeWeekRemaining: 73, codexWeekRemaining: value,
                                     codexWeekResetAt: reset, codexReadingAt: at),
                         at: Date(timeIntervalSince1970: Double(at)))
        }
        capture(0, 0, old)
        capture(1, 100, new)
        capture(2, 0, old)
        capture(3, 100, new + 1)
        capture(4, 72, new)
        capture(5, 74, new)
        capture(6, 72, new)
        store.flushPendingWrites()
        struct Saved: Decodable { let points: [QuotaHistoryPoint] }
        let disk = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url))
        try expect(disk.points[2].codexWeekRemaining == 0, "preserve raw replay evidence")
        for view in [store, QuotaHistoryStore(fileURL: url)] {
            let rows = view.points
            try expect(rows.compactMap(\.codexWeekRemaining) == [0, 100, 100, 72, 72],
                       "exclude the retired window and isolated same-cycle bounce")
            try expect(rows.count == 7 && rows[2].claudeWeekRemaining == 73,
                       "preserve the minute and other tools")
            let chart = QuotaHistoryProjection(points: rows, tool: .codex)
            try expect(chart.recoveryEvents.count == 1 && chart.dropEvents.map(\.drop) == [28],
                       "keep only the real refill and actual consumption")
        }
        capture(7, 100, new + 600)
        capture(8, 72, new + 600)
        capture(9, 74, new + 900)
        capture(10, 72, new + 600)
        try expect(store.points[7].codexWeekRemaining == 100 && store.points[9].codexWeekRemaining == 74,
                   "do not suppress a real refill or a forward change of deadline")
        capture(11, 100, new + 660)
        capture(12, 0, new + 660)
        capture(13, 100, new + 750)
        try expect(store.points.suffix(3).compactMap(\.codexWeekRemaining) == [100, 0, 100],
                   "a real short cycle must survive even when both neighbors are full")
    }

    private static func checkRecovery() throws {
        let base = 1_800_000_000
        func codex(_ offset: Int, _ remaining: Double?) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: base + offset, codexWeekRemaining: remaining)
        }
        let reset = codex(120, 100)
        let points = [
            codex(0, 0), codex(60, nil), reset, codex(180, 99),
            codex(3600, 98), codex(26 * 3600, 77),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .codex)
        try expect(projection.recoveryEvents.count == 1, "0 -> 100 must be a recovery across a missing reading")
        let recovery = projection.recoveryEvents[0]
        try expect(recovery.previousRemaining == 0 && recovery.remaining == 100 && recovery.isFullRecovery,
                   "recovery must preserve zero and the full-quota reading")
        try expect(projection.changeEvents.count == 4 && projection.dropEvents.count == 3,
                   "recent changes must include the recovery and subsequent usage")
        try expect(projection.markerData.contains { $0.id == recovery.id && $0.activity.isEmpty },
                   "a recovery needs a chart marker even without token activity")
        try expect(projection.lineData.contains { $0.remaining == 100 },
                   "line compaction must retain the recovery to 100")

        let now = Date(timeIntervalSince1970: TimeInterval(base + 26 * 3600))
        let start = now.addingTimeInterval(-24 * 3600)
        let visible = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= start.timeIntervalSince1970 }, tool: .codex)
        try expect(visible.recoveryEvents.isEmpty, "yesterday's reset can fall outside the 24h chart")
        try expect(QuotaHistoryProjection.latestRecovery(from: points, tool: .codex)?.id == recovery.id,
                   "the latest-recovery notice must use the full retained history")
        let weekStart = now.addingTimeInterval(-7 * 24 * 3600)
        let week = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= weekStart.timeIntervalSince1970 }, tool: .codex)
        try expect(week.recoveryEvents.first?.id == recovery.id, "the one-week chart must reveal that recovery")

        let partial = QuotaHistoryProjection(
            points: [codex(0, 40), codex(60, 41), codex(120, 65)], tool: .codex)
        try expect(partial.recoveryEvents.count == 1 && !partial.recoveryEvents[0].isFullRecovery,
                   "small rises stay quiet; a large partial rise must not be labelled full")
        try expect(QuotaHistoryProjection.latestRecovery(from: partial.points, tool: .codex)?.remaining == 65,
                   "the notice and visible events must use the same recovery rules")
        let topUp = QuotaHistoryProjection(points: [codex(0, 99), codex(60, 100)], tool: .codex)
        try expect(topUp.recoveryEvents.first?.isFullRecovery == true,
                   "a rise to exactly 100 must remain visible even below the large-rise threshold")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-reset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("quota_history.json")
        let store = QuotaHistoryStore(fileURL: url)
        store.record(QuotaCapture(codexWeekRemaining: 0), at: Date(timeIntervalSince1970: TimeInterval(base)))
        store.record(QuotaCapture(codexWeekRemaining: 100), at: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: url)
        try expect(reloaded.points.map(\.codexWeekRemaining) == [0, 100],
                   "a recorded reset must survive a store reload without treating zero as missing")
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

    /// 每天用了多少额度（issue #85）。
    private static func checkDailyConsumption() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = 1_800_000_000 - 1_800_000_000 % 86_400
        let hour = 3600
        func codex(_ offset: Int, _ remaining: Double) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: day + offset, codexWeekRemaining: remaining)
        }
        let points = [
            // 第一天：从 00:30 采到 23:30，82 → 75，用掉 7 个点
            codex(hour / 2, 82), codex(10 * hour, 80), codex(23 * hour + hour / 2, 75),
            // 第二天：75 → 72，回满到 97，再用到 90；中间 90 → 91 的小回升不算回满也不抵扣
            codex(24 * hour + hour / 2, 75), codex(30 * hour, 72), codex(31 * hour, 97),
            codex(40 * hour, 90), codex(41 * hour, 91), codex(47 * hour + hour / 2, 88),
            // 第三天：只在下午有采样，前一晚到中午的下降都记在这天，标「约」
            codex(62 * hour, 85),
        ]
        let rows = QuotaHistoryProjection.dailyConsumption(
            from: points, tool: .codex, calendar: calendar, now: Date(timeIntervalSince1970: Double(day + 3 * 86400)))
        try expect(rows.count == 3, "one row per calendar day: \(rows.count)")
        try expect(rows.allSatisfy { $0.consumed == 0 && !$0.isComplete },
                   "legacy snapshots cannot establish verified daily subtotals")
        try expect(rows[2].legacyReference == 7 && rows[1].legacyReference == 13,
                   "legacy same-day drops stay available as a separate reference")
        try expect(rows[0].legacyReference == 0,
                   "legacy cross-midnight drops must not be assigned to a day")

        // 夜里没用、读数过期不留快照：空档里额度没动，两天都说得准
        let quietNight = QuotaHistoryProjection.dailyConsumption(
            from: [codex(hour / 2, 60), codex(18 * hour, 55), codex(34 * hour, 55),
                   codex(40 * hour, 50)],
            tool: .codex, calendar: calendar, now: Date(timeIntervalSince1970: Double(day + 3 * 86400)))
        try expect(quietNight.count == 2 && quietNight.allSatisfy { !$0.isComplete },
                   "an overnight gap without any drop is not approximate")
        try expect(quietNight[0].legacyReference == 5 && quietNight[1].legacyReference == 5,
                   "each day keeps its own drops")

        // 最早那天之前没有记录，开头缺采样时说不准
        let partialStart = QuotaHistoryProjection.dailyConsumption(
            from: [codex(12 * hour, 60), codex(20 * hour, 55)], tool: .codex, calendar: calendar, now: Date(timeIntervalSince1970: Double(day + 3 * 86400)))
        try expect(partialStart.count == 1 && !partialStart[0].isComplete,
                   "the oldest day starting late is approximate")
    }

    private static func checkCodexDailyConsumptionIgnoresRebounds() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = 1_800_000_000 - 1_800_000_000 % 86_400
        let reset = day + 6 * 86_400

        func codex(_ offset: Int, _ remaining: Double, resetAt: Int? = nil) -> QuotaHistoryPoint {
            let at = day + offset
            return QuotaHistoryPoint(timestamp: at, codexWeekRemaining: remaining,
                                     codexWeekResetAt: resetAt ?? reset, codexReadingAt: at)
        }

        let points = [
            codex(0, 35), codex(60, 33),
            codex(120, 36, resetAt: reset + 1), codex(180, 33),
            QuotaHistoryPoint(timestamp: day + 240), codex(300, 36), codex(360, 31),
            codex(23 * 3600 + 58 * 60, 34),
            codex(86_400 + 60, 32), codex(86_400 + 120, 28),
            // A real refill starts a new baseline for that day's remaining usage.
            codex(86_400 + 180, 100, resetAt: reset + 86_400),
            codex(86_400 + 240, 95, resetAt: reset + 86_400),
        ]
        let now = Date(timeIntervalSince1970: Double(day + 86_400 + 240))
        let rows = QuotaHistoryProjection.dailyConsumption(
            from: points, tool: .codex, calendar: calendar, now: now)

        try expect(rows.count == 2, "expected two days of measured Codex usage")
        try expect(rows[1].consumed == 4 && !rows[1].isComplete,
                   "same-cycle rebounds and a missing sample must not double-count a drop")
        try expect(rows[0].consumed == 8 && rows[0].refills == 1 && rows[0].unassignedDrop == 0,
                   "retain the cycle low across midnight and start fresh after a confirmed refill")
        let overnight = QuotaHistoryProjection.dailyConsumption(
            from: [codex(86_400 - 60, 35), codex(86_400 + 60, 32), codex(86_400 + 120, 30)],
            tool: .codex, calendar: calendar, now: now)
        try expect(overnight.first?.consumed == 2 && overnight.first?.unassignedDrop == 3,
                   "a new low across midnight must stay unassigned")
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
        _ condition: @autoclosure () -> Bool,
        _ message: String
    ) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
