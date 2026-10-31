import Foundation

@main
struct CodexOutputRateCheck {
    static func main() throws {
        L10n.forcedLanguage = .zh
        let json = #"""
        {"metric":"request_output_v1", "start":120, "end":330, "ready":true, "partial":false, "points":[
            {"timestamp":120,"model":"model-b","output":50},
            {"timestamp":120,"model":"model-a","output":100},
            {"timestamp":300,"model":"model-a","output":25},
            {"timestamp":300,"model":"model-c","output":10}
        ], "samples":[
            {"id":"a2","timestamp":240,"model":"model-a","timing":"turn","tokens":1000,"milliseconds":1000},
            {"id":"inferred","timestamp":240,"model":"model-a","timing":"inferred","tokens":2000,"milliseconds":20000},
            {"id":"a1","timestamp":180,"model":"model-a","timing":"turn","tokens":1000,"milliseconds":10000},
            {"id":"b","timestamp":240,"model":"model-b","timing":"inferred","tokens":1000,"milliseconds":10000}
        ]}
        """#
        let payload = try JSONDecoder().decode(CodexOutputRatePayload.self, from: Data(json.utf8))
        try expect(payload.isCompatible, "request metric must be explicit")
        try expect(payload.models == ["model-a", "model-b", "model-c"], "models without timing must remain selectable")
        let a = payload.summary(model: "model-a")
        try expect(a.count == 3 && a.tokens == 4000 && a.milliseconds == 31000, "all sources use the same token/time contract")
        try expect(abs(a.perSecond! - 4000 / 31.0) < 0.001, "do not average request TPS or include idle wall time")
        try expect(a.turnCount == 2 && a.inferredCount == 1 && a.timingLabel == "含日志推算", "mixed provenance must be visible")
        try expect(payload.summary(model: "model-b").timingLabel == "日志推算", "inferred timing must not claim a strict floor")
        try expect(payload.speeds(model: "model-a").map(\.id) == ["a1", "a2", "inferred"], "samples must be ordered and filtered")
        try expect(payload.summary().count == 4, "all-model summary counts each request once")
        try expect(payload.summary(model: "model-c").perSecond == nil, "missing evidence is unavailable, not zero")
        try expect(payload.speeds(model: "missing").isEmpty, "absent models cannot leak other samples")
        try expect(payload.totalOutput(model: "model-a") == 125 && payload.totalOutput() == 185, "token totals stay independent of timing")
        var empty = payload
        empty.samples = []
        try expect(empty.summary().count == 0 && empty.summary().perSecond == nil, "idle periods add no fabricated zero-speed samples")
        var overlapping = payload
        overlapping.samples = [
            .init(id: "c1", timestamp: 200, model: "model-a", timing: .turn, tokens: 500, milliseconds: 5000),
            .init(id: "c2", timestamp: 200, model: "model-a", timing: .turn, tokens: 500, milliseconds: 5000)
        ]
        try expect(overlapping.summary().perSecond == 100, "parallel requests must not add their speed")
        try expect(overlapping.summary().timingLabel == "轮次计时", "native turn timing is not called decode speed")
        overlapping.samples += [
            .init(id: "invalid", timestamp: 200, model: "model-a", timing: .turn, tokens: 500, milliseconds: 0),
            .init(id: "future", timestamp: 331, model: "model-a", timing: .turn, tokens: 500, milliseconds: 5000),
            .init(id: "past", timestamp: 119, model: "model-a", timing: .turn, tokens: 500, milliseconds: 5000)
        ]
        try expect(overlapping.summary().count == 2, "invalid or out-of-range samples do not count")
        var incompatible = payload
        incompatible.metric = "old_decode_or_floor"
        try expect(!incompatible.isCompatible && incompatible.speeds().isEmpty, "old script output must not be relabelled")
        print("codex output rate checks passed")
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: message, code: 1) }
    }
}
