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
    private var analyzedAt: Date?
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

    // The home summary shares the detail cache, and never queues a second scan.
    func loadPreview() {
        guard !inFlight else { return }
        if let attemptedAt, (0..<25).contains(clock().timeIntervalSince(attemptedAt)) { return }
        load(.today, force: true)
    }

    func discardPendingRefresh() {
        pending = nil
    }

    func load(_ span: CodexOutputSpan, force: Bool = false) {
        let now = clock()
        if inFlight {
            if force { pending = span }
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
        let lastAnalysis = analyzedAt
        let previous = payload
        work {
            let identity = self.run(["--codex-output-rate-identity"])
                .flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let result: CodexOutputRatePayload?
            var analyzed = false
            let retryPartial = force && now.timeIntervalSince(lastAnalysis ?? .distantPast) >= 60
            if let identity, !identity.isEmpty, let previous, previous.identity == identity,
               previous.ready, (!previous.partial || !retryPartial), self.covers(previous, now: now) {
                result = previous
            } else if let identity, !identity.isEmpty {
                analyzed = true
                if let data = self.run(["--codex-output-rate", "--period", "analysis"]),
                   let decoded = try? JSONDecoder().decode(CodexOutputRatePayload.self, from: data),
                   decoded.isCompatible, decoded.identity?.isEmpty == false {
                    // The collector may publish between the probe and query.
                    // The query identifies its own committed snapshot.
                    result = decoded
                } else { result = nil }
            } else { result = nil }
            self.finish {
                self.inFlight = false
                // Work is serialized: a pending ordinary refresh cannot have
                // published newer data. Publish this valid result first so a
                // slow initial analysis is not starved by frequent refreshes.
                if analyzed { self.analyzedAt = self.clock() }
                if let result {
                    if analyzed || self.payload == nil { self.payload = result }
                    self.checkedAt = self.clock()
                    if !self.failures.isEmpty { self.failures = [] }
                } else {
                    let failure = Set(CodexOutputSpan.allCases.map(\.rawValue))
                    if self.failures != failure { self.failures = failure }
                }
                if let pending = self.pending {
                    self.pending = nil
                    self.load(pending, force: true)
                }
            }
        }
    }
}
