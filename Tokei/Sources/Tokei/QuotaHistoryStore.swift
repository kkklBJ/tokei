import Combine
import Foundation

struct QuotaModelActivity: Codable, Equatable, Identifiable {
    var model: String
    var tokenDelta: Int

    var id: String { model }
}

struct QuotaHistoryPoint: Codable, Equatable, Identifiable {
    var timestamp: Int
    var claudeFiveHourRemaining: Double?
    var claudeWeekRemaining: Double?
    var claudeFableWeekRemaining: Double?
    var codexWeekRemaining: Double?
    var claudeWeekResetAt: Int?
    var codexWeekResetAt: Int?
    var claudeReadingAt: Int?
    var codexReadingAt: Int?
    var geminiWeekRemaining: Double?
    var geminiFiveHourRemaining: Double?
    var geminiReadingAt: Int?
    var geminiFiveHourReadingAt: Int?
    var geminiWeekResetAt: Int?
    var fromCodexLog: Bool? = nil
    var claudeActivity: [QuotaModelActivity] = []
    var codexActivity: [QuotaModelActivity] = []

    var id: Int { timestamp }
}

struct QuotaCapture {
    var claudeFiveHourRemaining: Double?
    var claudeWeekRemaining: Double?
    var claudeFableWeekRemaining: Double?
    var codexWeekRemaining: Double?
    var claudeWeekResetAt: Int?
    var codexWeekResetAt: Int?
    var claudeReadingAt: Int?
    var codexReadingAt: Int?
    var geminiWeekRemaining: Double?
    var geminiFiveHourRemaining: Double?
    var geminiReadingAt: Int?
    var geminiFiveHourReadingAt: Int?
    var geminiWeekResetAt: Int?
    var claudeModelTotals: [String: Int]
    var codexModelTotals: [String: Int]

    init(
        claudeFiveHourRemaining: Double? = nil,
        claudeWeekRemaining: Double? = nil,
        claudeFableWeekRemaining: Double? = nil,
        codexWeekRemaining: Double? = nil,
        claudeWeekResetAt: Int? = nil,
        codexWeekResetAt: Int? = nil,
        claudeReadingAt: Int? = nil,
        codexReadingAt: Int? = nil,
        geminiWeekRemaining: Double? = nil,
        geminiFiveHourRemaining: Double? = nil,
        geminiReadingAt: Int? = nil,
        geminiFiveHourReadingAt: Int? = nil,
        geminiWeekResetAt: Int? = nil,
        claudeModelTotals: [String: Int] = [:],
        codexModelTotals: [String: Int] = [:]
    ) {
        self.claudeFiveHourRemaining = claudeFiveHourRemaining
        self.claudeWeekRemaining = claudeWeekRemaining
        self.claudeFableWeekRemaining = claudeFableWeekRemaining
        self.codexWeekRemaining = codexWeekRemaining
        self.claudeWeekResetAt = claudeWeekResetAt
        self.codexWeekResetAt = codexWeekResetAt
        self.claudeReadingAt = claudeReadingAt
        self.codexReadingAt = codexReadingAt
        self.geminiWeekRemaining = geminiWeekRemaining
        self.geminiFiveHourRemaining = geminiFiveHourRemaining
        self.geminiReadingAt = geminiReadingAt
        self.geminiFiveHourReadingAt = geminiFiveHourReadingAt
        self.geminiWeekResetAt = geminiWeekResetAt
        self.claudeModelTotals = claudeModelTotals
        self.codexModelTotals = codexModelTotals
    }
}

private struct QuotaHistoryState: Codable {
    var version = 1
    var points: [QuotaHistoryPoint] = []
    var lastClaudeModelTotals: [String: Int] = [:]
    var lastCodexModelTotals: [String: Int] = [:]
    var hasClaudeBaseline = false
    var hasCodexBaseline = false
    var claudeBaselineDay: Int?
    var codexBaselineDay: Int?
}

final class QuotaHistoryStore: ObservableObject {
    static let shared = QuotaHistoryStore(archiveURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/quota_history_archive.json"))

    @Published private(set) var points: [QuotaHistoryPoint]

    private let fileURL: URL
    private let retentionSeconds: Int
    // Keep the collector's seven-day file unchanged. Rotate older observations
    // once a day instead of rewriting a month of snapshots every minute.
    private let archiveURL: URL?
    private var archive: [QuotaHistoryPoint] = []
    private var displayArchive: [QuotaHistoryPoint] = []
    private var rotatedDay: Int?
    private let persistenceQueue = DispatchQueue(label: "tokei.history.persistence", qos: .utility)
    private var state: QuotaHistoryState

    init(
        fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/quota_history.json"),
        retentionHours: Int = 24 * 7, archiveURL: URL? = nil
    ) {
        self.fileURL = fileURL
        self.archiveURL = archiveURL
        if let archiveURL, FileManager.default.fileExists(atPath: archiveURL.path) {
            do {
                archive = try JSONDecoder().decode([QuotaHistoryPoint].self,
                    from: Data(contentsOf: archiveURL)).sorted { $0.timestamp < $1.timestamp }
                displayArchive = Self.codexReadingsForDisplay(archive)
            } catch {
                // Preserve a damaged archive for recovery.
                rotatedDay = -1
                fputs("Tokei quota archive unavailable: \(error)\n", stderr)
            }
        }
        retentionSeconds = max(24, retentionHours) * 60 * 60
        state = Self.loadState(from: fileURL)
        state.points.sort { $0.timestamp < $1.timestamp }
        points = Self.codexReadingsForDisplay(state.points)
    }

    /// Keep the raw snapshots on disk. All charts and statistics share this view.
    /// A repeated cached observation is one reading, even across several minutes.
    static func codexReadingsForDisplay(_ raw: [QuotaHistoryPoint]) -> [QuotaHistoryPoint] {
        guard raw.count >= 3 else { return raw }
        var result = raw
        var index = 1
        while index < raw.count - 1 {
            let first = index
            let sample = raw[index]
            index += 1
            guard let at = sample.codexReadingAt, let reset = sample.codexWeekResetAt,
                  let value = sample.codexWeekRemaining, value < 100, value >= 0, reset > at else { continue }
            while index < raw.count && raw[index].codexReadingAt == at
                && raw[index].codexWeekResetAt == reset && raw[index].codexWeekRemaining == value {
                index += 1
            }
            guard index < raw.count else { break }
            let before = raw[first - 1], after = raw[index]
            guard let left = before.codexReadingAt, let right = after.codexReadingAt,
                  left > 0, left < at, at < right, right - left <= 360,
                  let prior = before.codexWeekRemaining, prior == after.codexWeekRemaining,
                  let deadline = before.codexWeekResetAt, let next = after.codexWeekResetAt,
                  min(deadline, next) > right, abs(deadline - next) <= 120 else { continue }
            // A retired deadline sandwiched between matching new readings, or
            // a small same-window rebound. Never erase a refill or a new deadline.
            let retired = reset < min(deadline, next) - 600 && value < prior
            let rebound = abs(reset - deadline) <= 2 && abs(reset - next) <= 2
                && value > prior && value - prior <= 3
            guard retired || rebound else { continue }
            for i in first..<index {
                result[i].codexWeekRemaining = nil
                result[i].codexWeekResetAt = nil
                result[i].codexReadingAt = nil
            }
        }
        return result
    }

    func record(_ capture: QuotaCapture, at date: Date = Date()) {
        let minute = Int(date.timeIntervalSince1970 / 60) * 60
        let day = Int(Calendar.current.startOfDay(for: date).timeIntervalSince1970)
        if archiveURL != nil, rotatedDay != day, rotatedDay != -1 {
            rotateHistory(day: day, minute: minute)
        }
        let cutoff = minute - retentionSeconds
        var changed = false

        if let first = state.points.first, first.timestamp < cutoff {
            state.points.removeFirst(state.points.prefix { $0.timestamp < cutoff }.count)
            changed = true
        }

        let claudeBaseline = prepareBaseline(
            previous: state.lastClaudeModelTotals,
            hasBaseline: state.hasClaudeBaseline,
            baselineDay: state.claudeBaselineDay,
            currentDay: day
        )
        let codexBaseline = prepareBaseline(
            previous: state.lastCodexModelTotals,
            hasBaseline: state.hasCodexBaseline,
            baselineDay: state.codexBaselineDay,
            currentDay: day
        )
        let claudeActivity = activity(
            current: capture.claudeModelTotals,
            previous: claudeBaseline.previous,
            hasBaseline: claudeBaseline.hasBaseline
        )
        let codexActivity = activity(
            current: capture.codexModelTotals,
            previous: codexBaseline.previous,
            hasBaseline: codexBaseline.hasBaseline
        )

        let nextClaudeBaseline = updatedBaseline(
            current: capture.claudeModelTotals,
            prepared: claudeBaseline,
            existingDay: state.claudeBaselineDay,
            currentDay: day
        )
        state.lastClaudeModelTotals = nextClaudeBaseline.totals
        state.hasClaudeBaseline = nextClaudeBaseline.hasBaseline
        state.claudeBaselineDay = nextClaudeBaseline.day

        let nextCodexBaseline = updatedBaseline(
            current: capture.codexModelTotals,
            prepared: codexBaseline,
            existingDay: state.codexBaselineDay,
            currentDay: day
        )
        state.lastCodexModelTotals = nextCodexBaseline.totals
        state.hasCodexBaseline = nextCodexBaseline.hasBaseline
        state.codexBaselineDay = nextCodexBaseline.day

        let incoming = QuotaHistoryPoint(
            timestamp: minute,
            claudeFiveHourRemaining: normalized(capture.claudeFiveHourRemaining),
            claudeWeekRemaining: normalized(capture.claudeWeekRemaining),
            claudeFableWeekRemaining: normalized(capture.claudeFableWeekRemaining),
            codexWeekRemaining: normalized(capture.codexWeekRemaining),
            claudeWeekResetAt: capture.claudeWeekResetAt,
            codexWeekResetAt: capture.codexWeekResetAt,
            claudeReadingAt: capture.claudeReadingAt,
            codexReadingAt: capture.codexReadingAt,
            geminiWeekRemaining: normalized(capture.geminiWeekRemaining),
            geminiFiveHourRemaining: normalized(capture.geminiFiveHourRemaining),
            geminiReadingAt: capture.geminiReadingAt,
            geminiFiveHourReadingAt: capture.geminiFiveHourReadingAt,
            geminiWeekResetAt: capture.geminiWeekResetAt,
            claudeActivity: claudeActivity,
            codexActivity: codexActivity
        )

        let hasUsefulData = incoming.claudeFiveHourRemaining != nil ||
            incoming.claudeWeekRemaining != nil ||
            incoming.claudeFableWeekRemaining != nil ||
            incoming.codexWeekRemaining != nil ||
            incoming.geminiWeekRemaining != nil || incoming.geminiFiveHourRemaining != nil ||
            !incoming.claudeActivity.isEmpty ||
            !incoming.codexActivity.isEmpty

        if hasUsefulData {
            if let lastIndex = state.points.indices.last, state.points[lastIndex].timestamp == minute {
                let merged = merge(state.points[lastIndex], with: incoming)
                if merged != state.points[lastIndex] {
                    state.points[lastIndex] = merged
                    changed = true
                }
            } else {
                state.points.append(incoming)
                changed = true
            }
        }

        if changed || nextClaudeBaseline.changed || nextCodexBaseline.changed {
            if changed { points = Self.codexReadingsForDisplay(state.points) }
            saveState()
        }
    }

    private func rotateHistory(day: Int, minute: Int) {
        guard let url = archiveURL else { return }
        let cutoff = minute - 30 * 86400
        // Keep two days of overlap so a missed midnight or sleep loses no samples.
        let upper = minute - max(0, retentionSeconds - 2 * 86400)
        let first = points.first?.timestamp ?? Int.max
        archive = archive.filter { $0.timestamp >= cutoff && $0.timestamp < first }
            + state.points.filter { $0.timestamp >= cutoff && $0.timestamp < upper }
        displayArchive = Self.codexReadingsForDisplay(archive)
        rotatedDay = day
        guard !archive.isEmpty || FileManager.default.fileExists(atPath: url.path) else { return }
        persistenceQueue.async { [archive] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try JSONEncoder().encode(archive).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                fputs("Tokei quota archive write failed: \(error)\n", stderr)
            }
        }
    }

    func flushPendingWrites() { persistenceQueue.sync {} }

    var earliestObservation: Date? {
        (archive.first ?? points.first).map { Date(timeIntervalSince1970: Double($0.timestamp)) }
    }

    func chartPoints(from start: Date, through end: Date) -> [QuotaHistoryPoint] {
        let lo = Int(start.timeIntervalSince1970.rounded(.up))
        let hi = Int(end.timeIntervalSince1970)
        let boundary = points.first?.timestamp ?? Int.max
        var result = lo < boundary ? displayArchive.filter {
            $0.timestamp >= lo && $0.timestamp < boundary && $0.timestamp <= hi
        } : []
        result.append(contentsOf: points.filter { $0.timestamp >= lo && $0.timestamp <= hi })
        return result
    }

    func points(since date: Date) -> [QuotaHistoryPoint] {
        let cutoff = Int(date.timeIntervalSince1970)
        return points.filter { $0.timestamp >= cutoff }
    }

    private static func loadState(from fileURL: URL) -> QuotaHistoryState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return QuotaHistoryState()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(QuotaHistoryState.self, from: data)
            guard decoded.version == 1 else {
                fputs("Tokei quota history version is unsupported: \(decoded.version)\n", stderr)
                return QuotaHistoryState()
            }
            return decoded
        } catch {
            fputs("Tokei quota history load failed: \(error)\n", stderr)
            return QuotaHistoryState()
        }
    }

    private func saveState() {
        // Publish points immediately and write immutable snapshots in capture order.
        persistenceQueue.async { [fileURL, state] in
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(state)
                try data.write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: fileURL.path
                )
            } catch {
                fputs("Tokei quota history write failed: \(error)\n", stderr)
            }
        }
    }

    private func normalized(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(100, max(0, value))
    }

    private func activity(
        current: [String: Int],
        previous: [String: Int],
        hasBaseline: Bool
    ) -> [QuotaModelActivity] {
        guard hasBaseline else { return [] }
        return current.compactMap { model, total in
            let delta = total - (previous[model] ?? 0)
            guard delta > 0 else { return nil }
            return QuotaModelActivity(model: model, tokenDelta: delta)
        }.sorted {
            if $0.tokenDelta == $1.tokenDelta { return $0.model < $1.model }
            return $0.tokenDelta > $1.tokenDelta
        }
    }

    private func prepareBaseline(
        previous: [String: Int],
        hasBaseline: Bool,
        baselineDay: Int?,
        currentDay: Int
    ) -> (previous: [String: Int], hasBaseline: Bool, dayChanged: Bool) {
        let dayChanged = baselineDay != nil && baselineDay != currentDay
        if dayChanged {
            return ([:], false, true)
        }
        return (previous, hasBaseline, false)
    }

    private func updatedBaseline(
        current: [String: Int],
        prepared: (previous: [String: Int], hasBaseline: Bool, dayChanged: Bool),
        existingDay: Int?,
        currentDay: Int
    ) -> (totals: [String: Int], hasBaseline: Bool, day: Int?, changed: Bool) {
        // A successful top-level refresh can still contain an empty tool range when one
        // scanner fails. Preserve a non-empty same-day baseline so recovery does not
        // attribute the whole day to one minute.
        let shouldReplace = prepared.dayChanged || !prepared.hasBaseline ||
            !current.isEmpty || prepared.previous.isEmpty
        guard shouldReplace else {
            return (prepared.previous, prepared.hasBaseline, existingDay, false)
        }
        let changed = prepared.previous != current ||
            !prepared.hasBaseline || existingDay != currentDay
        return (current, true, currentDay, changed)
    }

    private func merge(
        _ existing: QuotaHistoryPoint,
        with incoming: QuotaHistoryPoint
    ) -> QuotaHistoryPoint {
        var merged = existing
        merged.claudeFiveHourRemaining =
            incoming.claudeFiveHourRemaining ?? existing.claudeFiveHourRemaining
        merged.claudeWeekRemaining =
            incoming.claudeWeekRemaining ?? existing.claudeWeekRemaining
        merged.claudeFableWeekRemaining =
            incoming.claudeFableWeekRemaining ?? existing.claudeFableWeekRemaining
        merged.codexWeekRemaining =
            incoming.codexWeekRemaining ?? existing.codexWeekRemaining
        // Keep a reading's value, observation time and cycle identity together.
        if incoming.claudeWeekRemaining != nil {
            merged.claudeWeekResetAt = incoming.claudeWeekResetAt
            merged.claudeReadingAt = incoming.claudeReadingAt
        }
        if incoming.codexWeekRemaining != nil {
            merged.codexWeekResetAt = incoming.codexWeekResetAt
            merged.codexReadingAt = incoming.codexReadingAt
        }
        if incoming.geminiWeekRemaining != nil {
            merged.geminiWeekRemaining = incoming.geminiWeekRemaining
            merged.geminiReadingAt = incoming.geminiReadingAt
            merged.geminiWeekResetAt = incoming.geminiWeekResetAt
        }
        if incoming.geminiFiveHourRemaining != nil {
            merged.geminiFiveHourRemaining = incoming.geminiFiveHourRemaining
            merged.geminiFiveHourReadingAt = incoming.geminiFiveHourReadingAt
        }
        merged.claudeActivity = mergeActivity(existing.claudeActivity, incoming.claudeActivity)
        merged.codexActivity = mergeActivity(existing.codexActivity, incoming.codexActivity)
        return merged
    }

    private func mergeActivity(
        _ existing: [QuotaModelActivity],
        _ incoming: [QuotaModelActivity]
    ) -> [QuotaModelActivity] {
        var totals = Dictionary(uniqueKeysWithValues: existing.map { ($0.model, $0.tokenDelta) })
        for activity in incoming {
            totals[activity.model, default: 0] += activity.tokenDelta
        }
        return totals.map { QuotaModelActivity(model: $0.key, tokenDelta: $0.value) }
            .sorted {
                if $0.tokenDelta == $1.tokenDelta { return $0.model < $1.model }
                return $0.tokenDelta > $1.tokenDelta
            }
    }
}
