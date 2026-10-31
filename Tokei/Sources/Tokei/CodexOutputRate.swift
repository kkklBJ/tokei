import Foundation

enum CodexOutputSpan: String, CaseIterable, Identifiable {
    case hour = "1h"
    case sixHours = "6h"
    case today

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hour: return L("近 1 小时")
        case .sixHours: return L("近 6 小时")
        case .today: return L("今天")
        }
    }
}


struct CodexOutputRatePoint: Codable {
    var timestamp: Int
    var model: String
    var output: Int
}

struct CodexSpeedSample: Codable, Identifiable {
    enum Timing: String, Codable {
        case turn, inferred
        var label: String { self == .turn ? L("轮次计时") : L("日志推算") }
    }
    var id: String
    var timestamp: Double
    var model: String
    var timing: Timing
    var tokens: Int
    var milliseconds: Int

    var date: Date { Date(timeIntervalSince1970: timestamp) }
    var perSecond: Double { Double(tokens) * 1000 / Double(milliseconds) }
}

struct CodexSpeedSummary {
    var count: Int
    var tokens: Int
    var milliseconds: Int
    var turnCount: Int
    var inferredCount: Int { count - turnCount }
    var timingLabel: String {
        if count == 0 { return "—" }
        if turnCount == count { return L("轮次计时") }
        return turnCount == 0 ? L("日志推算") : L("含日志推算")
    }
    var perSecond: Double? {
        milliseconds > 0 ? Double(tokens) * 1000 / Double(milliseconds) : nil
    }
}

struct CodexOutputRatePayload: Codable {
    static let requestMetric = "request_output_v1"
    var metric: String
    var identity: String? = nil
    var next_event_at: Int? = nil
    var start: Int
    var end: Int
    var ready: Bool
    var partial: Bool
    var points: [CodexOutputRatePoint]
    var samples: [CodexSpeedSample]

    var isCompatible: Bool { metric == Self.requestMetric }

    var models: [String] { Array(Set(points.map(\.model))).sorted() }

    func speeds(model: String = "") -> [CodexSpeedSample] {
        guard isCompatible else { return [] }
        return samples.filter {
            (model.isEmpty || $0.model == model) && $0.tokens > 0 && $0.milliseconds > 0
                && $0.timestamp >= Double(start) && $0.timestamp <= Double(end)
        }.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }

    /// Sum matching token/time windows; concurrent requests never add their speeds.
    func summary(model: String = "") -> CodexSpeedSummary {
        let matching = speeds(model: model)
        return CodexSpeedSummary(count: matching.count,
            tokens: matching.reduce(0) { $0 + $1.tokens },
            milliseconds: matching.reduce(0) { $0 + $1.milliseconds },
            turnCount: matching.filter { $0.timing == .turn }.count)
    }

    func totalOutput(model: String = "") -> Int {
        points.filter { model.isEmpty || $0.model == model }.reduce(0) { $0 + $1.output }
    }
}


extension CodexOutputRatePayload {
    func sliced(_ span: CodexOutputSpan, now: Date = Date()) -> Self {
        let end = Int(now.timeIntervalSince1970)
        let minute = end / 60 * 60
        let start = span == .today ? Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
            : minute - (span == .sixHours ? 359 : 59) * 60
        var result = self
        result.start = start
        result.end = end
        result.points = points.filter { $0.timestamp >= start && $0.timestamp <= end }
        result.samples = samples.filter { $0.timestamp >= Double(start) && $0.timestamp <= Double(end) }
        return result
    }
}
