import Foundation

enum QuotaHistoryTool: String, CaseIterable, Identifiable {
    case claude = "Claude Code"
    case codex = "Codex"
    case gemini = "Gemini"

    init?(cardID: String) {
        guard let match = Self.allCases.first(where: { $0.cardID == cardID }) else { return nil }
        self = match
    }

    var cardID: String {
        switch self {
        case .claude: return "claude"
        case .gemini: return "gemini"
        case .codex: return "codex"
        }
    }

    var weeklyWindow: String { self == .claude ? windowNames[1] : windowNames[0] }

    func weekly(_ p: QuotaHistoryPoint) -> (remaining: Double?, observed: Int?, reset: Int?) {
        switch self {
        case .codex: return (p.codexWeekRemaining, p.codexReadingAt, p.codexWeekResetAt)
        case .claude: return (p.claudeWeekRemaining, p.claudeReadingAt, p.claudeWeekResetAt)
        case .gemini: return (p.geminiWeekRemaining, p.geminiReadingAt, p.geminiWeekResetAt)
        }
    }

    var id: String { rawValue }

    var windowNames: [String] {
        switch self {
        case .claude:
            // 数据里的窗口标识（历史记录按它存），显示时再过 L()。
            return ["5 小时", "周 · 全部", "周 · Fable"] // l10n-ignore
        case .gemini:
            return ["周", "5 小时"] // l10n-ignore
        case .codex:
            return ["周"] // l10n-ignore
        }
    }
}

struct QuotaChartDatum: Identifiable {
    var timestamp: Date
    var remaining: Double
    var window: String
    var activity: [QuotaModelActivity]

    var segment = 0
    var id: String { "\(Int(timestamp.timeIntervalSince1970)):\(window)" }
}

struct QuotaChangeEvent: Identifiable {
    var timestamp: Date
    var durationMinutes: Int
    var window: String
    var previousRemaining: Double
    var remaining: Double
    var activity: [QuotaModelActivity]

    var id: String { "\(Int(timestamp.timeIntervalSince1970)):\(window)" }
    var change: Double { remaining - previousRemaining }
    var drop: Double { -change }
    var isRecovery: Bool { change > 0 }
    var isFullRecovery: Bool { isRecovery && remaining == 100 }
}

struct QuotaActivityEvent: Identifiable {
    var timestamp: Int
    var activity: [QuotaModelActivity]

    var id: Int { timestamp }
}

struct QuotaHoverRow: Identifiable {
    var window: String
    var remaining: Double

    var id: String { window }
}

struct QuotaHoverSample: Identifiable {
    var timestamp: Date
    var rows: [QuotaHoverRow]
    var activity: [QuotaModelActivity]

    var fromCodexLog = false
    var id: Int { Int(timestamp.timeIntervalSince1970) / 60 }
}

/// 某个本地自然日里，一个额度窗口被用掉了多少个百分点（issue #85）。
struct QuotaDailyConsumption: Identifiable {
    var dayStart: Date
    var window: String
    /// 当天可归属的下降量。Codex 同一周期内只累计低于已观测最低值的部分。
    var consumed: Double
    /// 有额度回升或跨已知到期点支持的周期切换次数。
    var refills: Int
    /// 这天的数说得准。采样空档跨过零点、期间又掉了额度时，说不清掉在哪天，
    /// 界面标「约」；空档里额度没动就不影响。
    var isComplete: Bool
    var legacyReference: Double = 0
    var unassignedDrop: Double = 0
    var observations: Int = 0
    var segments: Int = 0

    var id: String { "\(Int(dayStart.timeIntervalSince1970)):\(window)" }
}

enum QuotaConsumptionRate {
    case available(perHour: Double, consumed: Double, start: Date, end: Date)
    case estimated(perHour: Double, consumed: Double, seconds: Int)
    case unavailable(String)
}

/// Precomputes all chart inputs once per SwiftUI body evaluation.
///
/// This keeps rendering linear in the number of history points. Flat line
/// segments and continuous activity runs are compacted without removing quota
/// changes, detailed events, or minute-level hover data.
struct QuotaHistoryProjection {
    var points: [QuotaHistoryPoint]
    var windowNames: [String]
    // Connect real endpoints for orientation only. Gaps never create samples.
    static let gapSeconds = 10 * 60
    var gaps: [(from: QuotaChartDatum, to: QuotaChartDatum)] = []
    var lineData: [QuotaChartDatum]
    var markerData: [QuotaChartDatum]
    var latestValues: [String: Double]
    private(set) var latestReadingAt: [String: Int] = [:]
    var latestDatumIDs: Set<String>
    var changeEvents: [QuotaChangeEvent]
    var dropEvents: [QuotaChangeEvent]
    var recoveryEvents: [QuotaChangeEvent]
    var activityEvents: [QuotaActivityEvent]
    var hoverSamples: [QuotaHoverSample]

    init(points: [QuotaHistoryPoint], tool: QuotaHistoryTool) {
        let windows = tool.windowNames
        self.points = points
        windowNames = windows

        var seriesByWindow = Dictionary(
            uniqueKeysWithValues: windows.map { ($0, [QuotaChartDatum]()) }
        )
        var latestValues: [String: Double] = [:]
        var latestByWindow: [String: QuotaChartDatum] = [:]
        var changes: [QuotaChangeEvent] = []
        var recoveryMarkers: [String: QuotaChartDatum] = [:]
        var previousByWindow: [String: (point: QuotaHistoryPoint, remaining: Double)] = [:]
        var activityEvents: [QuotaActivityEvent] = []
        var hoverSamples: [QuotaHoverSample] = []
        hoverSamples.reserveCapacity(points.count)

        var segments: [String: Int] = [:]
        for point in points {
            let pointActivity = Self.activity(for: point, tool: tool)
            if !pointActivity.isEmpty {
                activityEvents.append(.init(timestamp: point.timestamp, activity: pointActivity))
            }

            let date = Date(timeIntervalSince1970: TimeInterval(point.timestamp))
            var hoverRows: [QuotaHoverRow] = []
            hoverRows.reserveCapacity(windows.count)
            for window in windows {
                guard let remaining = Self.value(for: window, point: point, tool: tool) else {
                    continue
                }
                let windowActivity = Self.activity(for: point, window: window, tool: tool)
                if let prior = previousByWindow[window], point.timestamp - prior.point.timestamp > Self.gapSeconds {
                    segments[window, default: 0] += 1
                }
                let datum = QuotaChartDatum(
                    timestamp: date,
                    remaining: remaining,
                    window: window,
                    activity: windowActivity, segment: segments[window] ?? 0
                )
                if let prior = latestByWindow[window], prior.segment != datum.segment {
                    gaps.append((prior, datum))
                }
                seriesByWindow[window, default: []].append(datum)
                latestValues[window] = remaining
                let fiveHour = tool == .gemini && window == "5 小时" // l10n-ignore
                latestReadingAt[window] = fiveHour ? point.geminiFiveHourReadingAt : tool.weekly(point).observed
                latestByWindow[window] = datum
                hoverRows.append(.init(window: window, remaining: remaining))

                if let previous = previousByWindow[window] {
                    let change = remaining - previous.remaining
                    let isRecovery = Self.isRecovery(from: previous.remaining, to: remaining)
                    if change <= -0.05 || isRecovery {
                        changes.append(.init(
                            timestamp: date,
                            durationMinutes: max(1, (point.timestamp - previous.point.timestamp) / 60),
                            window: window,
                            previousRemaining: previous.remaining,
                            remaining: remaining,
                            activity: windowActivity
                        ))
                        if isRecovery { recoveryMarkers[datum.id] = datum }
                    }
                }
                previousByWindow[window] = (point, remaining)
            }
            if !hoverRows.isEmpty {
                hoverSamples.append(.init(
                    timestamp: date,
                    rows: hoverRows,
                    activity: pointActivity, fromCodexLog: tool == .codex && point.fromCodexLog == true
                ))
            }
        }

        let latestDatumIDs = Set(latestByWindow.values.map(\.id))
        var markerByID = Dictionary(
            uniqueKeysWithValues: latestByWindow.values.map { ($0.id, $0) }
        )
        markerByID.merge(recoveryMarkers) { _, recovery in recovery }
        var lineData: [QuotaChartDatum] = []
        for window in windows {
            let series = seriesByWindow[window] ?? []
            lineData.append(contentsOf: Self.compactFlatSegments(series))

            var previousActivitySignature: String?
            for datum in series {
                let signature = Self.activitySignature(datum.activity)
                if let signature, signature != previousActivitySignature {
                    markerByID[datum.id] = datum
                }
                previousActivitySignature = signature
            }
        }

        self.latestValues = latestValues
        self.latestDatumIDs = latestDatumIDs
        self.lineData = lineData
        markerData = markerByID.values.sorted {
            if $0.timestamp == $1.timestamp {
                return (windows.firstIndex(of: $0.window) ?? Int.max) <
                    (windows.firstIndex(of: $1.window) ?? Int.max)
            }
            return $0.timestamp < $1.timestamp
        }
        changeEvents = changes.sorted { $0.timestamp > $1.timestamp }
        dropEvents = changeEvents.filter { !$0.isRecovery }
        recoveryEvents = changeEvents.filter(\.isRecovery)
        self.activityEvents = activityEvents.reversed()
        self.hoverSamples = hoverSamples
    }

    /// Weekly quota only: different quota windows are not interchangeable.
    /// Observation times, not repeated polling times, define the measured span.
    static func sixHourConsumptionRate(
        points: [QuotaHistoryPoint], tool: QuotaHistoryTool, now: Date
    ) -> QuotaConsumptionRate {
        struct Reading {
            var timestamp: Int
            var remaining: Double
            var resetAt: Int
        }
        let end = Int(now.timeIntervalSince1970)
        let cutoff = end - 6 * 3600
        // The live quota cache refreshes every 5 minutes; allow one poll of slack.
        let edgeTolerance = 6 * 60
        let maximumGap = 10 * 60
        var readings: [Reading] = []
        var missingMetadata = false
        let captures = points.filter {
            $0.timestamp >= cutoff - maximumGap && $0.timestamp <= end
        }.sorted { $0.timestamp < $1.timestamp }
        for point in captures {
            guard let remaining = tool.weekly(point).remaining else {
                continue
            }
            guard remaining.isFinite, (0...100).contains(remaining) else { continue }
            guard let observedAt = tool.weekly(point).observed,
                  let resetAt = tool.weekly(point).reset else {
                missingMetadata = true
                continue
            }
            // Minute buckets can already contain a reading later than the reference clock.
            guard observedAt > 0, observedAt <= point.timestamp + 60,
                  observedAt <= end, resetAt > observedAt else { continue }
            if let previous = readings.last {
                guard observedAt >= previous.timestamp else {
                    return .unavailable("检测到读数时间回退") // l10n-ignore: localized at presentation
                }
                if observedAt == previous.timestamp {
                    guard remaining == previous.remaining, resetAt == previous.resetAt else {
                        return .unavailable("同一时刻的额度读数不一致") // l10n-ignore: localized at presentation
                    }
                    continue // Reusing one cached response is not another observation.
                }
            }
            readings.append(Reading(timestamp: observedAt, remaining: remaining, resetAt: resetAt))
        }
        guard let firstIndex = readings.firstIndex(where: { $0.timestamp >= cutoff }),
              let last = readings.last else {
            if missingMetadata { return .unavailable("旧记录缺少读数时间或周期") } // l10n-ignore: localized at presentation
            return .unavailable("等待有效额度读数") // l10n-ignore: localized at presentation
        }
        guard end - last.timestamp <= edgeTolerance, last.resetAt > end else {
            return .unavailable("最新额度读数已过期") // l10n-ignore: localized at presentation
        }
        // Include the preceding observation when validating the starting anchor;
        // a spike exactly on the six-hour boundary must not become consumption.
        let validation = readings[max(0, firstIndex - 1)...]
        var cycleReset = readings[validation.startIndex].resetAt
        var cycleLow = readings[validation.startIndex].remaining
        let first = readings[firstIndex]
        var partial = first.timestamp - cutoff > edgeTolerance
        var consumed = 0.0
        var seconds = 0
        for (previous, current) in zip(validation, validation.dropFirst()) {
            let same = sameWeeklyCycle(previousReset: cycleReset, reset: current.resetAt,
                                       previousAt: previous.timestamp, at: current.timestamp,
                                       previousRemaining: previous.remaining, remaining: current.remaining)
            if !same {
                // Neither a refill nor a corrected deadline is a measurable interval.
                let refill = current.timestamp >= cycleReset
                    || isRecovery(from: previous.remaining, to: current.remaining)
                cycleLow = tool == .codex && !refill ? min(cycleLow, current.remaining) : current.remaining
                cycleReset = current.resetAt
                partial = true
                continue
            }
            guard current.remaining <= previous.remaining + 1e-9 else {
                return .unavailable("检测到同周期额度回跳") // l10n-ignore: localized at presentation
            }
            let drop = max(0, cycleLow - current.remaining)
            cycleLow = min(cycleLow, current.remaining)
            guard previous.timestamp >= cutoff else { continue }
            let interval = current.timestamp - previous.timestamp
            guard interval <= maximumGap else { partial = true; continue }
            seconds += interval
            consumed += drop
        }
        guard seconds > 0 else {
            return .unavailable("等待有效额度读数") // l10n-ignore: localized at presentation
        }
        if partial {
            return .estimated(perHour: consumed * 3600 / Double(seconds), consumed: consumed, seconds: seconds)
        }
        return .available(
            perHour: consumed * 3600 / Double(last.timestamp - first.timestamp),
            consumed: consumed,
            start: Date(timeIntervalSince1970: Double(first.timestamp)),
            end: Date(timeIntervalSince1970: Double(last.timestamp))
        )
    }

    /// 最近一次明显回升取全部留存快照，避免被当前图表的 24h 范围隐藏。
    /// 这里只描述实际读数的变化，不推断是否使用了重置卡。
    static func latestRecovery(
        from points: [QuotaHistoryPoint],
        tool: QuotaHistoryTool
    ) -> QuotaChangeEvent? {
        var previous: [String: (point: QuotaHistoryPoint, remaining: Double)] = [:]
        var latest: QuotaChangeEvent?
        for point in points {
            for window in tool.windowNames {
                guard let remaining = value(for: window, point: point, tool: tool) else { continue }
                if let prior = previous[window], isRecovery(from: prior.remaining, to: remaining) {
                    latest = QuotaChangeEvent(
                        timestamp: Date(timeIntervalSince1970: TimeInterval(point.timestamp)),
                        durationMinutes: max(1, (point.timestamp - prior.point.timestamp) / 60),
                        window: window,
                        previousRemaining: prior.remaining,
                        remaining: remaining,
                        activity: activity(for: point, window: window, tool: tool)
                    )
                }
                previous[window] = (point, remaining)
            }
        }
        return latest
    }

    private static func isRecovery(from previous: Double, to remaining: Double) -> Bool {
        let increase = remaining - previous
        return increase >= 10 || (remaining == 100 && increase >= 0.05)
    }

    /// Reset countdowns may vary by seconds for the same weekly window. Keep
    /// the established anchor (not a chain of adjacent corrections), and never
    /// merge across its expiry or a quota recovery. The bounds mirror the
    /// collector's 120-second jitter / 10-minute fresh-correction policy.
    private static func sameWeeklyCycle(
        previousReset: Int, reset: Int, previousAt: Int, at: Int,
        previousRemaining: Double, remaining: Double
    ) -> Bool {
        guard at < previousReset else { return false }
        if reset == previousReset { return true }
        guard !isRecovery(from: previousRemaining, to: remaining) else { return false }
        let difference = abs(Double(reset) - Double(previousReset))
        return difference <= 120 || (difference <= 600 && at - previousAt <= 600
                                    && remaining <= previousRemaining)
    }

    /// Daily observed drops within a known weekly cycle. Reset corrections do
    /// not drop valid same-day differences; cross-midnight changes stay separate.
    static func dailyConsumption(
        from points: [QuotaHistoryPoint], tool: QuotaHistoryTool,
        calendar: Calendar = .current,
        edgeTolerance: TimeInterval = 6 * 60, now: Date = Date()
    ) -> [QuotaDailyConsumption] {
        struct Day {
            var consumed = 0.0, legacy = 0.0, unassigned = 0.0
            var refills = 0, observations = 0, segments = 0
            var first = Int.max, last = Int.min
            var uncertain = false
        }
        struct Reading { var at: Int; var value: Double; var reset: Int }
        let window = tool.weeklyWindow // l10n-ignore: persisted window identity
        func start(_ at: Int) -> Date {
            calendar.startOfDay(for: Date(timeIntervalSince1970: Double(at)))
        }
        func fields(_ p: QuotaHistoryPoint) -> (Double?, Int?, Int?) {
            tool.weekly(p)
        }
        let endTime = Int(now.timeIntervalSince1970)
        let sorted = points.filter {
            $0.timestamp <= endTime && (tool.weekly($0).observed ?? $0.timestamp) <= endTime
        }.sorted { $0.timestamp < $1.timestamp }
        var identities: [Int: Reading] = [:], conflicts: Set<Int> = []
        for p in sorted {
            let (value, at, reset) = fields(p)
            if let value, let at, let reset {
                if let old = identities[at], old.value != value || old.reset != reset { conflicts.insert(at) }
                identities[at] = Reading(at: at, value: value, reset: reset)
            }
        }
        let knownMinutes = Set(sorted.compactMap { p -> Int? in
            let (_, at, reset) = fields(p)
            return at != nil && reset != nil ? at! / 60 : nil
        })
        var days: [Date: Day] = [:]
        var previous: Reading?, legacy: (at: Int, value: Double)?
        var codexCycleLow: Double?
        var seen: Set<Int> = []
        func breakContinuity() {
            // Keep the last valid Codex reading across missing samples so a
            // rebound after a gap cannot reintroduce already counted usage.
            if tool != .codex { previous = nil }
        }
        for p in sorted {
            let (value, at, reset) = fields(p)
            if at == nil && reset == nil && knownMinutes.contains(p.timestamp / 60) { continue }
            guard let value else {
                if let previous { days[start(previous.at)]?.uncertain = true }
                breakContinuity(); legacy = nil; continue
            }
            let dayKey = start(at ?? p.timestamp)
            var day = days[dayKey] ?? Day()
            guard value.isFinite, (0...100).contains(value) else {
                day.uncertain = true; days[dayKey] = day; breakContinuity(); legacy = nil; continue
            }
            guard let at, let reset else {
                day.uncertain = true
                if at == nil && reset == nil && !knownMinutes.contains(p.timestamp / 60) {
                    if let prior = legacy, start(prior.at) == dayKey, p.timestamp > prior.at {
                        day.legacy += max(0, prior.value - value)
                    }
                    legacy = (p.timestamp, value)
                } else { legacy = nil }
                days[dayKey] = day; breakContinuity(); continue
            }
            legacy = nil
            guard !conflicts.contains(at) else {
                day.uncertain = true; days[dayKey] = day; breakContinuity(); continue
            }
            if seen.contains(at) { continue } // a cached response is one observation
            guard at > 0, at <= p.timestamp + 60, p.timestamp - at <= 6 * 60,
                  reset > at, previous.map({ at > $0.at }) ?? true else {
                day.uncertain = true; days[dayKey] = day; breakContinuity(); continue
            }
            seen.insert(at)
            day.observations += 1; day.first = min(day.first, at); day.last = max(day.last, at)
            var cycleReset = reset
            var cycleLow = value
            if let prior = previous {
                let priorDay = start(prior.at)
                if !sameWeeklyCycle(previousReset: prior.reset, reset: reset,
                                    previousAt: prior.at, at: at,
                                    previousRemaining: prior.value, remaining: value) {
                    if at >= prior.reset || isRecovery(from: prior.value, to: value) {
                        day.refills += 1
                    } else {
                        // A changed reset without boundary/recovery evidence is
                        // uncertain, not proof that the quota actually reset.
                        day.uncertain = true
                        // Re-anchor without counting the ambiguous interval. Retain the
                        // cycle low so a rebound cannot be charged a second time.
                        if tool == .codex { cycleLow = min(codexCycleLow ?? prior.value, value) }
                    }
                } else {
                    cycleReset = prior.reset
                    let baseline = codexCycleLow ?? prior.value
                    cycleLow = min(baseline, value)
                    let drop = baseline - cycleLow
                    if priorDay == dayKey {
                        day.segments += 1
                        day.consumed += drop
                        if at - prior.at > 10 * 60 || value > prior.value { day.uncertain = true }
                    } else {
                        day.unassigned += drop
                        day.uncertain = true
                        days[priorDay]?.uncertain = true
                    }
                }
            }
            if tool == .codex { codexCycleLow = cycleLow }
            previous = Reading(at: at, value: value, reset: cycleReset)
            days[dayKey] = day
        }
        return days.map { key, day in
            let end = calendar.date(byAdding: .day, value: 1, to: key) ?? key
            let observedEnd = min(end.timeIntervalSince1970, now.timeIntervalSince1970)
            let complete = day.segments > 0 && !day.uncertain
                && Double(day.first) - key.timeIntervalSince1970 <= edgeTolerance
                && observedEnd - Double(day.last) <= edgeTolerance
            return QuotaDailyConsumption(dayStart: key, window: window, consumed: day.consumed,
                refills: day.refills, isComplete: complete, legacyReference: day.legacy,
                unassignedDrop: day.unassigned, observations: day.observations, segments: day.segments)
        }.sorted { $0.dayStart > $1.dayStart }
    }

    func nearestHoverSample(to date: Date) -> QuotaHoverSample? {
        guard !hoverSamples.isEmpty else { return nil }
        var lower = 0
        var upper = hoverSamples.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if hoverSamples[middle].timestamp < date {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        if lower == 0 { return hoverSamples[0] }
        if lower == hoverSamples.count { return hoverSamples[hoverSamples.count - 1] }
        let before = hoverSamples[lower - 1]
        let after = hoverSamples[lower]
        return abs(before.timestamp.timeIntervalSince(date))
            <= abs(after.timestamp.timeIntervalSince(date)) ? before : after
    }

    // Preserve actual change times. Shorten only the flat lead-in to a small
    // drop, so nearby drops join smoothly without rounding a refill or a gap.
    func trendLine(duration: TimeInterval) -> [QuotaChartDatum] {
        guard duration > 3600 else { return lineData }
        let lead = min(45 * 60, (duration - 3600) / 36)
        var result: [QuotaChartDatum] = []
        result.reserveCapacity(lineData.count)
        for sample in lineData {
            if let last = result.last, last.window == sample.window,
               last.segment == sample.segment, last.remaining != sample.remaining {
                let drop = last.remaining - sample.remaining
                let ramp = drop > 0 && drop <= 2 ? lead : 1
                let edge = sample.timestamp.addingTimeInterval(-ramp)
                if result.count >= 2 {
                    let prev = result[result.count - 2]
                    if prev.window == last.window && prev.segment == last.segment &&
                        prev.remaining == last.remaining {
                        result.removeLast()
                    }
                }
                if let start = result.last, edge.timeIntervalSince(start.timestamp) >= 1 {
                    var shoulder = last
                    shoulder.timestamp = edge
                    result.append(shoulder)
                }
            }
            result.append(sample)
        }
        return result
    }

    /// Keeps both sides of every value transition, plus the first and last
    /// samples, so a step chart remains visually exact while flat minute-by-
    /// minute plateaus no longer create hundreds of redundant marks.
    private static func compactFlatSegments(
        _ series: [QuotaChartDatum]
    ) -> [QuotaChartDatum] {
        guard series.count > 2 else { return series }

        var compacted: [QuotaChartDatum] = [series[0]]
        compacted.reserveCapacity(min(series.count, 128))
        for index in 1 ..< series.count - 1 {
            let previous = series[index - 1]
            let current = series[index]
            let next = series[index + 1]
            if current.segment != previous.segment || current.segment != next.segment ||
                current.remaining != previous.remaining ||
                current.remaining != next.remaining {
                compacted.append(current)
            }
        }
        compacted.append(series[series.count - 1])
        return compacted
    }

    private static func activitySignature(
        _ activity: [QuotaModelActivity]
    ) -> String? {
        guard !activity.isEmpty else { return nil }
        let models = activity
            .map { $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .sorted()
        guard !models.isEmpty else { return nil }
        return models.joined(separator: "\u{1F}")
    }

    private static func activity(
        for point: QuotaHistoryPoint,
        tool: QuotaHistoryTool
    ) -> [QuotaModelActivity] {
        if tool == .gemini { return [] }
        guard tool == .codex else { return point.claudeActivity }
        return point.codexActivity.filter {
            $0.model.localizedCaseInsensitiveCompare("Codex Auto Review") != .orderedSame &&
            $0.model.localizedCaseInsensitiveCompare("codex-auto-review") != .orderedSame &&
            $0.model.localizedCaseInsensitiveCompare("openai/codex-auto-review") != .orderedSame
        }
    }

    private static func activity(
        for point: QuotaHistoryPoint,
        window: String,
        tool: QuotaHistoryTool
    ) -> [QuotaModelActivity] {
        let all = activity(for: point, tool: tool)
        guard tool == .claude, window == "周 · Fable" else { return all } // l10n-ignore
        return all.filter { $0.model.localizedCaseInsensitiveContains("fable") }
    }

    private static func value(
        for window: String,
        point: QuotaHistoryPoint,
        tool: QuotaHistoryTool
    ) -> Double? {
        switch (tool, window) {
        case (.claude, "5 小时"): // l10n-ignore
            return point.claudeFiveHourRemaining
        case (.claude, "周 · 全部"): // l10n-ignore
            return point.claudeWeekRemaining
        case (.claude, "周 · Fable"): // l10n-ignore
            return point.claudeFableWeekRemaining
        case (.gemini, "周"): return point.geminiWeekRemaining // l10n-ignore
        case (.gemini, "5 小时"): return point.geminiFiveHourRemaining // l10n-ignore
        case (.codex, "周"): // l10n-ignore
            return point.codexWeekRemaining
        default:
            return nil
        }
    }
}


/// Reuse daily sorting/aggregation across chart hovers and page reopenings.
final class QuotaTrendCache {
    static let shared = QuotaTrendCache()
    private var points: [QuotaHistoryPoint] = []
    private var tool: QuotaHistoryTool?
    private var zone: String?
    private var minute = Int.min
    private var nextObservation = Int.max
    private var rows: [QuotaDailyConsumption] = []
    private var rate: QuotaConsumptionRate = .unavailable("等待有效额度读数") // l10n-ignore: localized at presentation

    func analysis(points: [QuotaHistoryPoint], tool: QuotaHistoryTool,
                  now: Date = Date(), calendar: Calendar = .current)
        -> (daily: [QuotaDailyConsumption], rate: QuotaConsumptionRate) {
        let timestamp = Int(now.timeIntervalSince1970)
        let minute = timestamp / 60
        if self.points != points || self.tool != tool || zone != calendar.timeZone.identifier
            || self.minute != minute || timestamp >= nextObservation {
            // The store is chronological. A pending reading can become usable
            // before the minute changes, without any change to the point itself.
            nextObservation = points.last.flatMap { tool.weekly($0).observed }
                .flatMap { $0 > timestamp ? $0 : nil } ?? Int.max
            self.points = points; self.tool = tool; zone = calendar.timeZone.identifier; self.minute = minute
            rows = QuotaHistoryProjection.dailyConsumption(from: points, tool: tool, calendar: calendar, now: now)
            rate = QuotaHistoryProjection.sixHourConsumptionRate(points: points, tool: tool, now: now)
        }
        return (rows, rate)
    }
}

/// A nil end follows the latest observation. A past window stays put during refreshes.
struct QuotaViewport: Equatable {
    static let maximum: TimeInterval = 30 * 86400
    static let minimum: TimeInterval = 3600
    var duration: TimeInterval = 86400
    var end: Date?

    func bounds(now: Date) -> ClosedRange<Date> {
        let right = min(now, max(now.addingTimeInterval(duration - Self.maximum), end ?? now))
        return right.addingTimeInterval(-duration)...right
    }

    func transformed(scale: Double = 1, anchor: Double = 0.5,
                     shift: Double = 0, now: Date) -> Self {
        guard scale.isFinite, scale > 0, anchor.isFinite, shift.isFinite else { return self }
        let length = min(Self.maximum, max(Self.minimum, duration / scale))
        let right = bounds(now: now).upperBound.addingTimeInterval(
            (length - duration) * (1 - min(1, max(0, anchor))) + shift * duration)
        let limit = now.addingTimeInterval(length - Self.maximum)
        let next = min(now, max(limit, right))
        return Self(duration: length, end: next >= now ? nil : next)
    }
}
