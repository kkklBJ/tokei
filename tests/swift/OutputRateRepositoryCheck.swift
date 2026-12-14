import Foundation
import Combine

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw NSError(domain: message, code: 1) }
}

@main struct OutputRateRepositoryCheck {
    static func main() throws {
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        var now = Date(timeIntervalSince1970: 25 * 3600)
        var identity = "a"
        var fail = false
        var partial = false
        var analyses = 0, probes = 0
        func run(_ args: [String]) -> Data? {
            if fail { return nil }
            if args[0] == "--codex-output-rate-identity" {
                probes += 1; return Data((identity + "\n").utf8)
            }
            analyses += 1
            let end = Int(now.timeIntervalSince1970)
            let payload = CodexOutputRatePayload(metric: "request_output_v1", identity: identity,
                start: end - 6 * 3600, end: end, ready: true, partial: partial,
                points: [.init(timestamp: end - 3700, model: "a", output: 300),
                         .init(timestamp: end - 1800, model: "b", output: 200)], samples: [])
            return try? JSONEncoder().encode(payload)
        }
        let repo = CodexOutputRateRepository(run: run, clock: { now }, work: { $0() }, finish: { $0() })
        repo.load(.hour)
        try check(analyses == 1 && probes == 1, "one analysis for initial page")
        repo.load(.sixHours); repo.load(.today); repo.load(.hour)
        try check(analyses == 1 && probes == 1, "time filters and reopening share the app-owned result")
        try check(repo.payloads["1h"]?.totalOutput() == 200, "narrow range filters in memory")
        try check(repo.payloads["6h"]?.totalOutput() == 500, "wider range already covered")
        try check(repo.payloads["today"]?.totalOutput() == 200, "calendar boundary is independent of six hours")
        try check(repo.payloads["6h"]?.totalOutput(model: "a") == 300 && analyses == 1, "model filtering never launches another process")
        var invalidations = 0
        let observer = repo.objectWillChange.sink { invalidations += 1 }
        repo.load(.hour, force: true)
        try check(probes == 2 && analyses == 1, "unchanged data refresh probes metadata only")
        try check(invalidations == 0, "metadata-only refresh must not invalidate charts")
        observer.cancel()
        identity = "b"; repo.load(.hour, force: true)
        try check(analyses == 2 && repo.payload?.identity == "b", "source identity invalidates analysis")
        now.addTimeInterval(61); repo.load(.hour)
        try check(analyses == 2, "unchanged source never repeats full timing analysis for a sliding range")
        now.addTimeInterval(40 * 60); repo.load(.hour)
        try check(analyses == 2 && repo.payloads["1h"]?.totalOutput() == 0,
                  "time slides and expires points inside the app")
        fail = true; repo.load(.hour, force: true)
        try check(repo.payload?.identity == "b" && !repo.failures.isEmpty, "failure keeps visibly stale prior data")
        fail = false; repo.load(.hour)
        try check(!repo.failures.isEmpty, "failure backoff avoids filter retry loops")
        now.addTimeInterval(16); repo.load(.hour)
        try check(repo.failures.isEmpty, "failure does not permanently poison the cache")
        partial = true; identity = "c"; repo.load(.hour, force: true)
        let partialCount = analyses
        repo.load(.sixHours)
        try check(analyses == partialCount, "partial result does not repeat full decoding on filter change")
        now.addTimeInterval(16); repo.load(.hour, force: true)
        try check(analyses == partialCount, "unchanged partial analysis is not repeated on every usage refresh")
        now.addTimeInterval(45); partial = false; repo.load(.hour, force: true)
        try check(analyses == partialCount + 1 && repo.payload?.partial == false, "partial result retries after bounded backoff")

        var jobs: [() -> Void] = []
        let queued = CodexOutputRateRepository(run: run, clock: { now }, work: { jobs.append($0) }, finish: { $0() })
        queued.load(.hour); queued.load(.sixHours)
        try check(jobs.count == 1, "concurrent pages coalesce")
        queued.load(.today, force: true)
        let first = jobs.removeFirst(); first()
        try check(queued.payload?.identity == "c" && jobs.count == 1, "ordinary pending refresh cannot starve the first valid result")
        let second = jobs.removeFirst(); second()
        try check(queued.payload?.identity == "c", "coalesced refresh eventually publishes current result")
        queued.load(.hour, force: true)
        queued.load(.today, force: true)
        queued.discardPendingRefresh()
        jobs.removeFirst()()
        try check(jobs.isEmpty && queued.payload != nil, "closing the panel drops the queued refresh only")
        queued.load(.today, force: true)
        try check(jobs.count == 1, "reopening can refresh again")
        jobs.removeFirst()()
        var probeIdentity = "probe", resultIdentity = "published-later"
        let advancing = CodexOutputRateRepository(run: { args in
            if args[0] == "--codex-output-rate-identity" { return Data(probeIdentity.utf8) }
            return try? JSONEncoder().encode(CodexOutputRatePayload(metric: "request_output_v1", identity: resultIdentity,
                start: 19 * 3600, end: 25 * 3600, ready: true, partial: false, points: [], samples: []))
        }, clock: { now }, work: { $0() }, finish: { $0() })
        advancing.load(.hour)
        try check(advancing.payload?.identity == resultIdentity, "query snapshot may be newer than its metadata probe")
        var futureNow = Date(timeIntervalSince1970: 25 * 3600)
        let deadline = Int(futureNow.timeIntervalSince1970) + 60
        var futureAnalyses = 0
        let future = CodexOutputRateRepository(run: { args in
            if args[0] == "--codex-output-rate-identity" { return Data("fixed".utf8) }
            futureAnalyses += 1
            let end = Int(futureNow.timeIntervalSince1970)
            let payload = CodexOutputRatePayload(metric: "request_output_v1", identity: "fixed",
                next_event_at: end < deadline ? deadline : nil, start: end - 6 * 3600,
                end: end, ready: true, partial: false,
                points: end < deadline ? [] : [.init(timestamp: deadline, model: "a", output: 500)], samples: [])
            return try? JSONEncoder().encode(payload)
        }, clock: { futureNow }, work: { $0() }, finish: { $0() })
        future.load(.hour); futureNow.addTimeInterval(61); future.load(.hour)
        try check(futureAnalyses == 2 && future.payloads["1h"]?.totalOutput() == 500,
                  "clock crossing a known future event invalidates unchanged source coverage")
        let latestAt = now.timeIntervalSince1970
        func sample(_ offset: Double, _ duration: Int = 1000) -> CodexSpeedSample {
            .init(id: String(offset), timestamp: latestAt + offset, model: "a", timing: .generation,
                  tokens: 60, milliseconds: duration)
        }
        var generation = CodexOutputRatePayload(metric: "request_output_v1",
            start: 0, end: Int(latestAt + 60), ready: true, partial: false, points: [], samples: [sample(0)],
            generation_samples: [sample(-10), sample(-1, 0), sample(30), sample(-90)])
        try check(generation.latestGeneration(now: now)?.timestamp == latestAt - 10,
                  "latest valid generation excludes future, invalid and request samples")
        generation.generation_samples = [sample(-20), sample(-60, 3000), sample(-3700), sample(-1, 0), sample(30)]
        let recent = generation.hourlyGeneration(now: now)["a"]
        try check(recent?.tokens == 120 && recent?.ms == 4000 && recent?.count == 2, "recent speed uses totals and excludes stale samples")
        generation.generation_samples = [sample(-86400)]
        try check(generation.latestGeneration(now: now) == nil, "yesterday is not a live sample")
        let preview = CodexOutputRateRepository(run: run, clock: { now }, work: { jobs.append($0) }, finish: { $0() })
        preview.loadPreview(); preview.loadPreview()
        try check(jobs.count == 1, "preview coalesces")
        jobs.removeFirst()()
        now.addTimeInterval(10); preview.loadPreview()
        try check(jobs.isEmpty, "no queued or immediate preview retry")
        now.addTimeInterval(20); preview.loadPreview()
        try check(jobs.count == 1, "visible preview checks fresh usage again")
        print("output repository checks passed")
    }
}
