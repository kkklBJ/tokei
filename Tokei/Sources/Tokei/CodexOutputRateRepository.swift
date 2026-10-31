import Combine
import Foundation

/// App-owned local analysis cache; model/time filtering stays inside the app.
final class CodexOutputRateRepository: ObservableObject {
    typealias Runner = ([String]) -> Data?
    typealias Scheduler = (@escaping () -> Void) -> Void
    @Published private(set) var payload: CodexOutputRatePayload?
    @Published private(set) var failures: Set<String> = []
    private let run: Runner
    private let clock: () -> Date
    private let work: Scheduler
    private let finish: Scheduler
    private var checkedAt: Date?
    private var attemptedAt: Date?
    private var inFlight = false
    private var generation = 0
    private var pending: CodexOutputSpan?

    init(run: @escaping Runner, clock: @escaping () -> Date = Date.init,
         work: @escaping Scheduler = { task in DispatchQueue.global(qos: .utility).async(execute: task) },
         finish: @escaping Scheduler = { task in DispatchQueue.main.async(execute: task) }) {
        self.run = run; self.clock = clock; self.work = work; self.finish = finish
    }

    var payloads: [String: CodexOutputRatePayload] {
        guard let payload else { return [:] }
        return Dictionary(uniqueKeysWithValues: CodexOutputSpan.allCases.map {
            ($0.rawValue, payload.sliced($0, now: clock()))
        })
    }

    private func covers(_ payload: CodexOutputRatePayload, now: Date) -> Bool {
        let required = min(Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970),
                           Int(now.timeIntervalSince1970) / 60 * 60 - 359 * 60)
        return payload.start <= required && payload.end <= Int(now.timeIntervalSince1970)
            && (payload.next_event_at.map { Int(now.timeIntervalSince1970) < $0 } ?? true)
    }

    func load(_ span: CodexOutputSpan, force: Bool = false) {
        let now = clock()
        if inFlight {
            if force { generation += 1; pending = span }
            return
        }
        // A partial/error result is retried on refresh or after a short
        // backoff; changing filters must not repeatedly decode the same log.
        if !force, let attemptedAt,
           (0..<15).contains(now.timeIntervalSince(attemptedAt)) { return }
        if !force, let payload, payload.ready, failures.isEmpty,
           covers(payload, now: now), let checkedAt,
           (0..<60).contains(now.timeIntervalSince(checkedAt)) { return }
        inFlight = true
        attemptedAt = now
        let token = generation
        let previous = payload
        work {
            let identity = self.run(["--codex-output-rate-identity"])
                .flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let result: CodexOutputRatePayload?
            if let identity, !identity.isEmpty, let previous, previous.identity == identity,
               previous.ready, (!previous.partial || !force), self.covers(previous, now: now) {
                result = previous
            } else if let identity, !identity.isEmpty,
                      let data = self.run(["--codex-output-rate", "--period", "analysis"]),
                      let decoded = try? JSONDecoder().decode(CodexOutputRatePayload.self, from: data),
                      decoded.isCompatible, decoded.identity == identity {
                result = decoded
            } else { result = nil }
            self.finish {
                self.inFlight = false
                if token == self.generation {
                    if let result {
                        self.payload = result
                        self.checkedAt = now
                        self.failures = []
                    } else {
                        // Keep the previous result, visibly stale, and retry on
                        // the next refresh instead of caching an empty failure.
                        self.failures = Set(CodexOutputSpan.allCases.map(\.rawValue))
                    }
                }
                if let pending = self.pending {
                    self.pending = nil
                    self.load(pending, force: true)
                }
            }
        }
    }
}
