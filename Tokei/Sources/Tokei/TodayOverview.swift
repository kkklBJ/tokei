import SwiftUI

enum InsightPage: CaseIterable, Identifiable {
    case quota, speed, daily, cycles
    var id: Self { self }
    var label: String {
        switch self {
        case .quota: return L("额度轨迹")
        case .speed: return L("生成速度")
        case .daily: return L("每日 Token")
        case .cycles: return L("额度周期")
        }
    }
}

struct CodexHeadline: View {
    @ObservedObject var store: Store
    let range: CodexRange
    let loadPreview: Bool
    var showName = false
    let showSpeed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TodayMetrics(total: range.tokens, sessions: range.sessions, cost: String(format: "$%.2f", range.cost),
                         hit: range.hit, perf: range.perf, tint: Theme.codex,
                         parts: [(L("输入"), range.in), (L("缓存读"), range.cached),
                                 (L("输出"), range.out), (L("其中推理"), range.reason)],
                         title: (showName ? "Codex · " : "") + L("今日总量"),
                         generationOnly: true, showSpeed: showSpeed)
            if !showName {
                ModelPerformanceTable(range: range, repository: store.codexOutputRate, showSpeed: showSpeed)
            }
        }
        // Opening the panel starts a collection. Wait for its published snapshot
        // rather than using the previous one and throttling the fresh result.
        .onAppear { if !store.isRefreshing { refresh() } }
        .onReceive(store.visibleUsageUpdates) { _ in refresh() }
    }

    private func refresh() {
        guard loadPreview, store.popoverVisible, !store.isOffline else { return }
        store.codexOutputRate.loadPreview()
    }

}

struct TodayMetrics: View {
    let total: Int
    let sessions: Int
    var cost: String
    let hit: Double?
    let perf: PerfStat?
    let tint: Color
    var parts: [(String, Int)]
    var title = L("今日总量")
    var generationOnly = false
    var showSpeed: (() -> Void)? = nil
    var compact = false

    private var speedMetric: some View {
        let generation = perf?.generation
        let pure = generationOnly || generation?.speed != nil
        let count = pure ? generation?.n : perf?.n
        let speed = pure ? generation?.speed : perf?.tps
        let label = pure ? L("今日均速") : ((perf?.en ?? 0) > 0 ? L("平均输出速度（含等待）") : L("平均输出速度"))
        return metric(label + " · tok/s", speedText((count ?? 0) > 0 ? speed : nil), mint,
                      L("%@ 个样本", String(count ?? 0)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .leading),
                                     count: compact ? 2 : 4), spacing: 9) {
                metric(title, Fmt.human(total), Theme.tPrimary, sessions > 0 ? L("%@ 个会话", String(sessions)) : "Token")
                    .help(Fmt.grouped(total) + " tokens")
                metric(L("等值 API 金额"), cost, Theme.tPrimary,
                       hit.map { L("缓存命中 %@", String(format: "%.1f%%", $0)) } ?? "—")
                    .help(L("按 API 价格估算"))
                if let showSpeed {
                    Button(action: showSpeed) { speedMetric }.buttonStyle(.plain)
                } else { speedMetric }
                metric(L("TTFT 中位数"), perf?.ttft.map(Fmt.seconds) ?? "—", tint,
                       L("%@ 个样本", String(perf?.tn ?? (perf?.ttft == nil ? 0 : perf?.n ?? 0))))
            }
            if !parts.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading),
                                         count: min(parts.count, compact ? 2 : 5)), spacing: 6) {
                    ForEach(parts.indices, id: \.self) { i in item(parts[i].0, parts[i].1) }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(.black.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func metric(_ label: String, _ value: String, _ color: Color, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: Theme.fontSize(11), weight: .medium)).foregroundStyle(Theme.tSecondary)
            Text(value).font(.system(size: Theme.fontSize(23), weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(color)
            Text(note).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func item(_ label: String, _ value: Int) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Theme.tTertiary)
            Text(Fmt.human(value)).monospacedDigit().fontWeight(.semibold).foregroundStyle(Theme.tPrimary)
        }
        .font(.system(size: Theme.fontSize(11))).lineLimit(1).minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(label + " · " + Fmt.grouped(value))
    }
}

private let mint = Color(red: 0.36, green: 0.87, blue: 0.75)

private func speedText(_ speed: Double?) -> String {
    speed.map { String(format: "%.1f", $0) } ?? "—"
}

private struct ModelPerformanceTable: View {
    let range: CodexRange
    @ObservedObject var repository: CodexOutputRateRepository
    let showSpeed: () -> Void
    @State private var expanded = false

    var body: some View {
        let rows = range.performanceRows(hourly: repository.payload?.hourlyGeneration() ?? [:])
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Button(action: showSpeed) {
                    HStack {
                        Text(L("生成速度") + " · tok/s").fontWeight(.semibold)
                        Spacer()
                        Text(L("本机近 1 小时")).frame(width: 112, alignment: .trailing)
                        Text(L("今日均速")).frame(width: 94, alignment: .trailing)
                        Text(L("TTFT 中位数")).frame(width: 104, alignment: .trailing)
                        Image(systemName: "chevron.right").frame(width: 12)
                    }.foregroundStyle(Theme.tSecondary).contentShape(Rectangle())
                }.buttonStyle(.plain)
                ForEach(rows.prefix(expanded ? rows.count : 3), id: \.name) { row in
                    HStack {
                        Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                        Spacer()
                        Text(speedText(row.hourly)).foregroundStyle(mint)
                            .frame(width: 112, alignment: .trailing)
                            .help(L("%@ 个样本", String(row.count)))
                        Text(speedText(row.today)).frame(width: 94, alignment: .trailing)
                        Text(row.ttft.map(Fmt.seconds) ?? "—").foregroundStyle(Theme.codex)
                            .frame(width: 104, alignment: .trailing)
                        Color.clear.frame(width: 12, height: 1)
                    }.monospacedDigit().fontWeight(.medium)
                }
                if rows.count > 3 {
                    Button(expanded ? L("收起") : L("全部模型") + " (\(rows.count))") { expanded.toggle() }
                        .buttonStyle(.plain).foregroundStyle(Theme.codex)
                }
                if !repository.failures.isEmpty || repository.payload?.generation_partial == true {
                    Text(repository.failures.isEmpty ? L("近一小时仅统计有效样本，日志不完整") : L("近一小时更新失败，显示上次样本"))
                        .foregroundStyle(Theme.tTertiary)
                }
            }.font(.system(size: Theme.fontSize(11))).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct ProviderPerformanceTable: View {
    let perf: PerfStat?
    let hourly: PerfStat?
    let tint: Color
    var expanded = false
    @State private var showAll = false

    var body: some View {
        let rows = (perf?.models ?? [:]).filter { $0.value.n > 0 }.sorted {
            $0.value.n == $1.value.n ? $0.key < $1.key : $0.value.n > $1.value.n
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L("平均输出速度") + " · tok/s")
                    Spacer()
                    Text(L("本机近 1 小时")).frame(width: 108, alignment: .trailing)
                    Text(L("今日均速")).frame(width: 96, alignment: .trailing)
                    Text(L("TTFT 中位数")).frame(width: 118, alignment: .trailing)
                }.foregroundStyle(Theme.tSecondary)
                ForEach(rows.prefix(expanded || showAll ? rows.count : 3), id: \.key) { row in
                    HStack {
                        Text(row.key).truncationMode(.middle).help(row.key)
                        Spacer()
                        let recent = hourly?.model(named: row.key)
                        Text(speedText(recent?.tps)).foregroundStyle(mint)
                            .frame(width: 108, alignment: .trailing)
                            .help(L("%@ 个样本", String(recent?.n ?? 0)))
                        Text(speedText(row.value.tps))
                            .frame(width: 96, alignment: .trailing)
                            .help(L("%@ 个样本", String(row.value.n)))
                        Text(row.value.ttft.map(Fmt.seconds) ?? "—").foregroundStyle(tint)
                            .frame(width: 118, alignment: .trailing)
                    }.monospacedDigit()
                }
                if !expanded && rows.count > 3 {
                    Button(showAll ? L("收起") : L("全部模型") + " (\(rows.count))") { showAll.toggle() }
                        .buttonStyle(.plain).foregroundStyle(tint)
                }
            }.font(.system(size: Theme.fontSize(11), weight: .medium)).lineLimit(1)
        } else if expanded {
            Text(L("暂无数据")).foregroundStyle(Theme.tSecondary)
        }
    }
}

struct TodayTrends: View {
    @ObservedObject var store: Store
    @ObservedObject var history: QuotaHistoryStore
    let tool: QuotaHistoryTool
    let usage: Usage
    private var tint: Color { tool == .codex ? Theme.codex : (tool == .gemini ? Theme.gemini : Theme.claude) }
    private var useSession: Bool {
        switch tool {
        case .codex: return false
        case .claude: return usage.claude.q7 == nil && usage.claude.q5 != nil
        case .gemini:
            let now = Int(Date().timeIntervalSince1970)
            return usage.antigravity.geminiWindow("weekly", now: now) == nil &&
                usage.antigravity.geminiWindow("5h", now: now) != nil
        }
    }

    private var live: (used: Double?, stamp: Int?, reset: Int?, stale: Bool) {
        switch tool {
        case .codex:
            let x = usage.codex
            return (x.pw, x.q_updated, x.rw, x.pw_stale == true)
        case .claude:
            let x = usage.claude
            if useSession { return (x.q5, x.q_updated, x.q5_reset, x.q5_stale == true) }
            return (x.q7, x.q_updated, x.q7_reset, x.q7_stale == true)
        case .gemini:
            let x = usage.antigravity
            let window = x.geminiWindow(useSession ? "5h" : "weekly", now: Int(Date().timeIntervalSince1970))
            return (window?.used_pct, x.updated, window?.reset, window == nil)
        }
    }
    var open: (InsightPage) -> Void
    @ObservedObject private var dashboard = DashboardRepository.shared
    @State private var dayIndex: Int?
    @State private var quotaIndex: Int?

    private func refresh() {
        guard store.popoverVisible, !store.isOffline else { return }
        dashboard.load(.all)
    }

    var body: some View {
        HStack(spacing: 12) {
            if tool == .codex || live.used != nil || history.points.contains(where: { tool.weekly($0).remaining != nil }) {
                trend(.quota, tint: tint) { quota }
            }
            trend(.daily, tint: Theme.claude) { daily }
        }
        // Opening the panel starts a collection. Wait for its published snapshot
        // rather than using the previous one and throttling the fresh result.
        .onAppear { if !store.isRefreshing { refresh() } }
        .onReceive(store.visibleUsageUpdates) { _ in refresh() }
    }

    private func trend<V: View>(_ page: InsightPage, tint: Color, @ViewBuilder content: () -> V) -> some View {
        Button { open(page) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: page == .quota ? "chart.xyaxis.line" : "chart.bar.fill").foregroundStyle(tint)
                    Text(page == .quota ? (useSession ? L("5h 剩余") : L("周额度剩余")) : L("每日 Token"))
                        .fontWeight(.semibold)
                    Spacer()
                    Text(page == .quota ? L("近 7 天") : L("全部工具 · 7 天"))
                        .foregroundStyle(Theme.tTertiary).font(.system(size: Theme.fontSize(9.5)))
                    Image(systemName: "chevron.right").foregroundStyle(Theme.tTertiary)
                }
                .font(.system(size: Theme.fontSize(11)))
                content()
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func readout(_ value: String, _ note: String, _ tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(value).font(.system(size: Theme.fontSize(17), weight: .bold, design: .rounded)).foregroundStyle(tint)
            Text(note).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tSecondary)
        }.monospacedDigit()
    }

    private var quota: some View {
        let now = Int(Date().timeIntervalSince1970 / 60) * 60
        let week = 7 * 86400
        let session = useSession
        let data = history.points
        let balance: (QuotaHistoryPoint) -> Double? = { point in
            if session { return tool == .gemini ? point.geminiFiveHourRemaining : point.claudeFiveHourRemaining }
            return tool.weekly(point).remaining
        }
        let hovered = quotaIndex.flatMap { data.indices.contains($0) ? data[$0] : nil }
        let last = data.last { balance($0) != nil }
        let current = live
        let value = hovered.flatMap { balance($0) } ?? current.used.map { 100 - $0 }
            ?? last.flatMap { balance($0) }
        let stamp = hovered?.timestamp ?? (current.used == nil ? last.flatMap { tool.weekly($0).observed } : current.stamp)
        let old = current.stale || current.used == nil || (stamp ?? 0) < now - 360
        let note = hovered != nil || old
            ? (hovered == nil ? L("上次读数") + " " : "") + (stamp.map { Self.date($0) } ?? "—")
            : (current.reset.map { L("%@ 重置", Fmt.reset($0)) } ?? "")
        return VStack(alignment: .leading, spacing: 5) {
            readout(value.map { String(format: "%.0f%%", $0) } ?? "—", note, tint)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                Canvas { context, size in
                    var curve = Path()
                    var gaps = Path()
                    var previous: Int?
                    for point in data {
                        guard let pct = balance(point) else { continue }
                        let x = w * Double(point.timestamp - now + week) / Double(week)
                        let y = 2 + (h - 4) * (1 - pct / 100)
                        let next = CGPoint(x: x, y: y)
                        if let previous, point.timestamp - previous <= QuotaHistoryProjection.gapSeconds {
                            curve.addLine(to: next)
                        } else {
                            if let end = curve.currentPoint {
                                gaps.move(to: end)
                                gaps.addLine(to: next)
                            }
                            curve.move(to: next)
                        }
                        previous = point.timestamp
                    }
                    for y in [2.0, h / 2, h - 2] {
                        var rule = Path()
                        rule.move(to: CGPoint(x: 0, y: y)); rule.addLine(to: CGPoint(x: w, y: y))
                        context.stroke(rule, with: .color(.white.opacity(0.10)), lineWidth: 0.6)
                    }
                    context.stroke(gaps, with: .color(tint.opacity(0.72)),
                                   style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [3, 2]))
                    context.stroke(curve, with: .color(tint), lineWidth: 1.7)
                }
                .overlay(alignment: .leading) {
                    if let point = hovered, w > 1 {
                        let x = w * Double(point.timestamp - now + week) / Double(week)
                        Rectangle()
                            .fill(tint.opacity(0.65))
                            .frame(width: 1, height: h)
                            .offset(x: min(w - 1, max(0, x - 0.5)))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case let .active(pos) = phase, w > 0 else { quotaIndex = nil; return }
                    let time = now - week + Int(pos.x / w * Double(week))
                    let i = data.partitionPoint(for: time)
                    quotaIndex = [i - 1, i].filter { data.indices.contains($0) && balance(data[$0]) != nil && abs(data[$0].timestamp - time) <= 600 }
                        .min { abs(data[$0].timestamp - time) < abs(data[$1].timestamp - time) }
                }
            }.frame(height: 52)
            .onChange(of: store.popoverVisible) { if !$0 { quotaIndex = nil } }
        }
    }

    private static func date(_ timestamp: Int) -> String {
        Date(timeIntervalSince1970: Double(timestamp)).formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    private var daily: some View {
        let payload = dashboard.payload(for: .all)
        let days = store.dailyTokenDays(local: payload?.daily ?? [], count: 7)
        let peak = max(days.map(\.tokens).max() ?? 0, 1)
        let active = days[dayIndex ?? 6]
        return VStack(alignment: .leading, spacing: 5) {
            readout(payload == nil ? "—" : Fmt.human(active.tokens),
                    dayIndex == nil ? L("今天") : active.key, Theme.claude)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Theme.claude.opacity(dayIndex == i || (dayIndex == nil && i == 6) ? 1 : 0.46))
                            .frame(height: day.tokens == 0 ? 1 : max(2, 34 * Double(day.tokens) / Double(peak)))
                        Text(String(day.key.suffix(2))).font(.system(size: Theme.fontSize(9), design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { dayIndex = i } else if dayIndex == i { dayIndex = nil }
                    }
                }
            }.frame(height: 52)
        }
    }
}

private extension Array where Element == QuotaHistoryPoint {
    func partitionPoint(for timestamp: Int) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if self[mid].timestamp < timestamp { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}


/// Use the same cycle snapshot as the detail page. No additional collector.
struct TodayCapacity: View {
    let cycle: QuotaCycle?
    let used: Double?
    let stale: Bool
    let tint: Color
    let open: () -> Void

    private var estimate: String {
        guard !stale, let used, (0...100).contains(used) else { return L("等待有效额度读数") }
        if used < QuotaCycle.minimumUsage { return L("用到 3% 后显示") }
        guard let cycle, cycle.used_pct == used, let projected = cycle.projectedTotal else {
            return L("等待本周期用量")
        }
        return "≈ " + Fmt.human(projected) + " Token"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "gauge.medium").foregroundStyle(tint)
                Text(L("周额度预估")).foregroundStyle(Theme.tSecondary)
                Text(estimate).fontWeight(.semibold).foregroundStyle(tint)
                Spacer(minLength: 3)
                if let cycle {
                    Text(L("本周期已用 %@ Token", Fmt.human(cycle.tokens)))
                }
                if let used, !stale {
                    Text(String(format: "· %.1f%%", used))
                }
                Image(systemName: "chevron.right")
            }
            .font(.system(size: Theme.fontSize(11))).monospacedDigit()
            .foregroundStyle(Theme.tSecondary).lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(L("本周期 Token ÷ 已用比例。按当前模型与缓存结构估算，实际可用量会变化。"))
    }
}


struct CodexCreditRow: View {
    let stats: CodexCreditStats

    private func amount(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func metric(_ label: String, _ value: String, tint: Color = Theme.tPrimary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tSecondary)
            Text(value).font(.system(size: Theme.fontSize(13), weight: .semibold))
                .monospacedDigit().foregroundStyle(tint)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let readAt = Date(timeIntervalSince1970: TimeInterval(stats.updated))
        let stale = Date().timeIntervalSince(readAt) > 3600
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                metric(L("积分余额"), amount(stats.balance), tint: Theme.codex)
                metric(L("今日净消耗"), amount(stats.today))
                metric(L("近 7 天净消耗"), amount(stats.week))
                metric(L("6.3 Astra 预估"), stats.astra_tokens.map { "≈ " + Fmt.human($0) + " Token" } ?? "—",
                       tint: Theme.codex)
            }
            if stale {
                Text(L("积分读数更新于 %@", readAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.codex.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        .help(L("按账户余额净下降统计，充值会抵消消耗。按本机近 7 天 GPT-6.3 Astra 的输入、缓存读取和输出比例估算剩余积分可用的 Token，含今天。样本不足时显示横线。"))
    }
}
