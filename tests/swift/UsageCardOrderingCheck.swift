import Foundation

private struct TokenCase: Decodable {
    let id: String
    let range: String
    let tokens: Int
}

private struct OrderCase: Decodable {
    let range: String
    let ids: [String]
    let expected: [String]
}

private struct Fixture: Decodable {
    let usage: Usage
    let cases: [TokenCase]
    let orders: [OrderCase]
}

private enum CheckFailure: Error {
    case mismatch(String)
}

@main
struct UsageCardOrderingCheck {
    static func main() throws {
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        guard [300, 120, 1.2, 0.075, 0.0125].map(Fmt.unitPrice) == ["300", "120", "1.2", "0.075", "0.0125"]
        else { throw CheckFailure.mismatch("unit price notation") }
        let quotaJSON = #"{"available":true,"updated":1000,"windows":[{"id":"antigravity-gemini-argon-weekly","used_pct":99},{"id":"antigravity-gemini-weekly","used_pct":23,"reset":1100},{"id":"antigravity-gemini-5h","usage_known":false,"used_pct":0}]}"#
        let quota = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data(quotaJSON.utf8))
        guard quota.geminiWindow("weekly", now: 1001)?.used_pct == 23,
              quota.geminiWindow("weekly", now: 1100) == nil,
              quota.geminiWindow("5h", now: 1001) == nil
        else { throw CheckFailure.mismatch("Gemini shared window isolation") }
        var codex = fixture.usage.codex
        codex.ranges.today.cost = 1.25
        codex.ranges.today.sessions = 2
        codex.reserveRanges?.today.cost = 0.75
        codex.reserveRanges?.today.sessions = 1
        guard codex.todayOverview.sessions == 0 else { throw CheckFailure.mismatch("legacy session overlap") }
        codex.ranges.today.combinedSessions = 2
        let total = codex.todayOverview
        guard total.tokens == UsageCardOrdering.tokens(for: "codex", usage: fixture.usage, range: .today),
              total.tokens == 1400, total.in == 120, total.cached == 1030, total.out == 250,
              total.reason == 190, total.cost == 2, total.sessions == 2,
              abs(total.hit - 100.0 * 1030 / 1150) < 0.0001, codex.ranges.today.tokens == 1300
        else { throw CheckFailure.mismatch("Codex overview must include Reserve exactly once") }
        for test in fixture.cases {
            let actual = UsageCardOrdering.tokens(for: test.id, usage: fixture.usage, range: RangeKey(rawValue: test.range)!)
            guard actual == test.tokens else {
                throw CheckFailure.mismatch("\(test.id)/\(test.range): \(actual), expected \(test.tokens)")
            }
        }
        for test in fixture.orders {
            let range = RangeKey(rawValue: test.range)!
            let actual = UsageCardOrdering.sorted(test.ids) { UsageCardOrdering.tokens(for: $0, usage: fixture.usage, range: range) }
            guard actual == test.expected else {
                throw CheckFailure.mismatch("\(test.range): \(actual), expected \(test.expected)")
            }
        }
        print("usage card ordering checks passed (\(fixture.cases.count) totals, \(fixture.orders.count) orders)")
    }
}
