import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw NSError(domain: message, code: 1) }
}

@main struct TrendContractCheck {
    static func main() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let base = Int(ISO8601DateFormatter().date(from: "2026-10-29T00:00:00+08:00")!.timeIntervalSince1970)
        let now = Date(timeIntervalSince1970: Double(base + 3 * 86400))
        let reset = base + 7 * 86400
        func point(_ minute: Int, _ value: Double, read: Int? = nil, cycle: Int? = nil) -> QuotaHistoryPoint {
            .init(timestamp: base + minute * 60, codexWeekRemaining: value,
                  codexWeekResetAt: cycle ?? reset, codexReadingAt: base + (read ?? minute) * 60)
        }
        func rows(_ points: [QuotaHistoryPoint]) -> [QuotaDailyConsumption] {
            QuotaHistoryProjection.dailyConsumption(from: points, tool: .codex, calendar: cal, now: now)
        }
        let valid = rows([point(600, 80), point(605, 70)])[0]
        try check(valid.consumed == 10 && valid.observations == 2 && valid.segments == 1, "same day verified drop")
        let repeats = rows([point(600, 80), point(601, 80, read: 600), point(605, 70), point(606, 70, read: 605)])[0]
        try check(repeats.consumed == 10 && repeats.observations == 2 && repeats.segments == 1, "cached responses do not extend coverage")
        let jitter = rows([point(600, 80), point(605, 78, cycle: reset + 1),
                           point(610, 75, cycle: reset - 1), point(615, 72, cycle: reset + 120),
                           point(620, 70, cycle: reset - 120)])[0]
        try check(jitter.consumed == 10 && jitter.refills == 0 && jitter.segments == 4,
                  "reset countdown jitter is not a new cycle and must not hide daily drops")
        let correction = rows([point(600, 80), point(605, 78),
                               point(610, 75, cycle: reset + 392), point(615, 70)])[0]
        try check(correction.consumed == 10 && correction.refills == 0,
                  "fresh reset correction without quota recovery stays in the established cycle")
        let recovery = rows([point(600, 20), point(605, 100, cycle: reset + 60),
                             point(610, 95, cycle: reset + 60)])[0]
        try check(recovery.refills == 1 && recovery.consumed == 5,
                  "a quota recovery with a changed reset must not be merged as jitter")
        let expiredReset = base + 605 * 60
        let boundary = rows([point(600, 20, cycle: expiredReset),
                             point(606, 19, cycle: expiredReset + 120)])[0]
        try check(boundary.refills == 1 && boundary.consumed == 0,
                  "crossing the established reset is a boundary even within jitter tolerance")
        let drift = rows((0...7).map { point(600 + $0 * 5, 80 - Double($0), cycle: reset + $0 * 100) })[0]
        try check(drift.refills == 0 && drift.segments == 6 && !drift.isComplete, "small adjacent changes cannot walk the established anchor without bound")
        let distant = rows([point(600, 80), point(605, 78), point(620, 75, cycle: reset + 392)])[0]
        try check(distant.refills == 0 && distant.consumed == 2 && !distant.isComplete,
                  "a reset correction after an observation gap is not assumed continuous")
        let unknownBoundary = rows([point(600, 80), point(605, 78),
                                    point(610, 75, cycle: reset + 86400)])[0]
        try check(unknownBoundary.refills == 0 && unknownBoundary.consumed == 2 && !unknownBoundary.isComplete,
                  "metadata changes alone cannot prove a quota refill or bridge a consumption interval")
        let rolling = rows([point(600, 90), point(605, 100, cycle: reset + 86400),
                            point(621, 100, cycle: reset + 87360), point(626, 97, cycle: reset + 87360),
                            point(631, 95, cycle: reset + 87360)])[0]
        try check(rolling.refills == 1 && rolling.consumed == 5, "rolling full-quota deadline must not freeze later drops")
        let cycles = rows([point(600, 80), point(605, 70), point(610, 100, cycle: reset + 86400), point(615, 95, cycle: reset + 86400)])[0]
        try check(cycles.consumed == 15 && cycles.refills == 1, "separate cycles retain both drops without netting reset")
        let cross = rows([point(1430, 80), point(1450, 70)])
        try check(cross.count == 2 && cross.allSatisfy { $0.consumed == 0 && !$0.isComplete }, "cross midnight is not attributed")
        try check(cross[0].unassignedDrop == 10 && cross[1].unassignedDrop == 0, "unassigned amount is disclosed once")
        let gap = rows([point(600, 80), point(660, 70)])[0]
        try check(gap.consumed == 10 && !gap.isComplete, "same day gap keeps approximate drop")
        // Codex carries its cycle low across gaps. Claude counts contiguous pairs.
        // Exercise both policies with identical inputs, including cached conflicts.
        func checkGap(_ samples: [QuotaHistoryPoint], codex: Double, claude: Double,
                      _ label: String) throws {
            let c = rows(samples)[0]
            let mirrored = samples.map {
                QuotaHistoryPoint(timestamp: $0.timestamp, claudeWeekRemaining: $0.codexWeekRemaining,
                                  claudeWeekResetAt: $0.codexWeekResetAt, claudeReadingAt: $0.codexReadingAt)
            }
            let a = QuotaHistoryProjection.dailyConsumption(from: mirrored, tool: .claude,
                                                            calendar: cal, now: now)[0]
            try check(c.consumed == codex && !c.isComplete && c.refills == 0, "Codex: " + label)
            try check(a.consumed == claude && !a.isComplete && a.refills == 0, "Claude: " + label)
        }
        try checkGap([point(600, 90), point(605, 80), point(610, 70, read: 540),
                      point(615, 60), point(620, 55)], codex: 35, claude: 15, "stale endpoint")
        let unknown = QuotaHistoryPoint(timestamp: base + 610 * 60, codexWeekRemaining: 70, codexReadingAt: base + 610 * 60)
        try checkGap([point(600, 90), point(605, 80), unknown, point(615, 60), point(620, 55)],
                     codex: 35, claude: 15, "unknown cycle")
        let legacy = [QuotaHistoryPoint(timestamp: base + 600 * 60, codexWeekRemaining: 80),
                      QuotaHistoryPoint(timestamp: base + 605 * 60, codexWeekRemaining: 70)]
        let old = rows(legacy)[0]
        try check(old.consumed == 0 && old.legacyReference == 10 && old.segments == 0 && !old.isComplete, "legacy reference remains separate")
        let overlap = rows(legacy + [point(600, 80), point(605, 70)])[0]
        try check(overlap.consumed == 10 && overlap.legacyReference == 0, "one observation cannot be counted in old and new paths")
        try check(rows([]).isEmpty, "no observations does not create complete zeros")
        let single = rows([point(600, 80)])[0]
        try check(single.observations == 1 && single.segments == 0 && !single.isComplete, "one point awaits a valid segment")
        let zero = rows([point(600, 80), point(605, 80)])[0]
        try check(zero.consumed == 0 && zero.segments == 1, "verified flat segment can show observed zero")
        try checkGap([point(600, 80), point(605, 70), point(610, 90), point(615, 85)],
                     codex: 10, claude: 15, "same-cycle rise")
        try checkGap([point(600, 90), point(605, 80), point(606, 70, read: 605),
                      point(610, 60), point(615, 55)], codex: 35, claude: 5, "conflicting readings")
        for count in [7, 30, 365] {
            let series = DailyTokenSeries.make(totals: ["2026-10-28": 100, "2026-10-29": 200, "2099-01-01": 999], days: count,
                                              now: Date(timeIntervalSince1970: Double(base + 3600)), calendar: cal)
            try check(series.count == count && series.reduce(0) { $0 + $1.tokens } == 300, "calendar fill and future exclusion")
            try check(series.last?.key == "2026-10-29", "local calendar day boundary")
        }
        print("trend contract checks passed")
    }
}
