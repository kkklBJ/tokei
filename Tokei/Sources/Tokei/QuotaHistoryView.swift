import Charts
import SwiftUI

private extension QuotaHistoryTool {
    var tint: Color { self == .gemini ? Theme.gemini : (self == .claude ? Theme.claude : Theme.codex) }
}

private enum QuotaHistorySpan: Int, CaseIterable, Identifiable {
    case hour = 1
    case sixHours = 6
    case day = 24
    case week = 168
    case month = 720

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .hour: return "1h"
        case .sixHours: return "6h"
        case .day: return "24h"
        case .week: return L("1周")
        case .month: return L("30天")
        }
    }
    var axisShowsDate: Bool { rawValue > 24 }
    var showsDailyTokens: Bool { false }
    var days: Int { max(rawValue / 24, 1) }
}

private struct QuotaHistoryFrame {
    var now: Date
    var start: Date
    var projection: QuotaHistoryProjection
    var latestRecovery: QuotaChangeEvent?
    /// 每天用了多少额度。取本机留着的全部快照（最多 7 天），不跟着上面的跨度走，
    /// 否则选 24h 时只剩今天和半个昨天。
    var rate: QuotaConsumptionRate
    var daily: [QuotaDailyConsumption]
}

struct QuotaHistoryView: View {
    private static let collapsedCycleLimit = 8

    @ObservedObject var history: QuotaHistoryStore
    let onLoad: () -> Void
    var codexCredits: CodexCreditStats? = nil
    var cyclesOnly = false
    var renderChart = true
    @State private var expandedEvents = false
    @State private var viewport = QuotaViewport()
    private var clock: Date {
        Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
    }
    @ObservedObject private var detail = QuotaDetailRepository.shared
    @AppStorage("quotaHistoryTool") private var tool: QuotaHistoryTool = .codex
    @State private var span: QuotaHistorySpan = .day
    @State private var cycleTool: String?
    @State private var showEmptyShortWeeks = false
    @State private var expandedCycleHistory: Set<String> = []

    /// 有周期数据的工具,固定顺序 —— 免得刷新一次卡片就换个位置。
    private var cycleTools: [String] {
        let present = Set((detail.payload?.cycles ?? []).map(\.tool))
        return ["claude", "codex", "grok"].filter(present.contains)
    }

    private var visibleCycleTools: [String] {
        guard let cycleTool, cycleTools.contains(cycleTool) else { return cycleTools }
        return [cycleTool]
    }

    private func currentCycle(_ tool: String) -> QuotaCycle? {
        (detail.payload?.cycles ?? []).first { $0.tool == tool && $0.current }
    }

    private func completedCycles(_ tool: String) -> [QuotaCycle] {
        (detail.payload?.cycles ?? [])
            .filter { $0.tool == tool && !$0.current }
            .sorted { $0.start > $1.start }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if cyclesOnly {
                cycleSection
            } else if renderChart {
                controls
                quotaCurveSection
            }
        }
        .onAppear { if cyclesOnly { onLoad() } }
        .onChange(of: cyclesOnly) { if $0 { onLoad() } }
    }

    @ViewBuilder
    private var quotaCurveSection: some View {
        let frame = makeFrame()
        Card(tint: tool.tint, liftsOnHover: false) {
            VStack(alignment: .leading, spacing: 10) {
                summary(frame.projection, rate: frame.rate)
                navigation(frame)
                ZStack {
                    quotaChart(frame)
                    if frame.projection.lineData.isEmpty {
                        Text(L("这段时间没有额度快照"))
                            .font(.system(size: Theme.fontSize(12))).foregroundStyle(Theme.tSecondary)
                            .allowsHitTesting(false)
                    }
                }
                HStack {
                    Text(viewport.duration >= QuotaViewport.maximum
                         ? L("已显示 30 天 · 双指张开放大 · 图外滚动")
                         : L("指针处缩放 · 横滑平移 · 图外上下滚动"))
                    Spacer()
                    if let first = history.earliestObservation {
                        Text(L("最早记录 %@", Self.eventTimeFormatter.string(from: first)))
                    }
                }
                .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                if !frame.projection.gaps.isEmpty || frame.projection.hoverSamples.contains(where: { $0.fromCodexLog }) {
                    HStack(spacing: 8) {
                        if !frame.projection.gaps.isEmpty {
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: 5))
                                p.addLine(to: CGPoint(x: 25, y: 5))
                            }
                            .stroke(tool.tint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .frame(width: 25, height: 10)
                            Text(L("虚线连接采样空档，不计入观测"))
                        }
                        Spacer()
                        let count = frame.projection.hoverSamples.filter { $0.fromCodexLog }.count
                        if count > 0 { Text(L("含 %@ 个日志补录点", Fmt.grouped(count))) }
                    }
                    .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tSecondary)
                }
            }
        }
        dailyConsumptionSection(frame.daily)
        DisclosureGroup(L("额度变化与模型活动"), isExpanded: $expandedEvents) {
            if expandedEvents {
                VStack(alignment: .leading, spacing: 12) {
                    if let recovery = frame.latestRecovery {
                        recoveryNotice(recovery, start: frame.start)
                    }
                    changesSection(frame.projection)
                    activitySection(frame.projection)
                    footnote
                }.padding(.top, 8)
            }
        }
        .font(.system(size: Theme.fontSize(11), weight: .medium))
        .foregroundStyle(Theme.tSecondary)
    }

    private func select(_ next: QuotaHistorySpan) {
        span = next
        viewport = QuotaViewport(duration: Double(next.rawValue * 3600))
    }

    private func navigation(_ frame: QuotaHistoryFrame) -> some View {
        HStack(spacing: 9) {
            Button { viewport = viewport.transformed(shift: -0.8, now: clock) } label: {
                Image(systemName: "chevron.left").frame(width: 20, height: 20)
            }.disabled(frame.start <= clock.addingTimeInterval(-QuotaViewport.maximum))
            Text(Self.eventTimeFormatter.string(from: frame.start) + "  –  " + Self.eventTimeFormatter.string(from: frame.now))
                .font(.system(size: Theme.fontSize(10.5), weight: .medium, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.8)
            Button { viewport = viewport.transformed(shift: 0.8, now: clock) } label: {
                Image(systemName: "chevron.right").frame(width: 20, height: 20)
            }.disabled(viewport.end == nil)
            Spacer()
            Button(L("7 天前")) {
                let day = Calendar.current.startOfDay(for: clock)
                if let end = Calendar.current.date(byAdding: .day, value: -6, to: day),
                   let start = Calendar.current.date(byAdding: .day, value: -7, to: day) {
                    span = .day
                    viewport = QuotaViewport(duration: end.timeIntervalSince(start), end: end)
                }
            }.foregroundStyle(Theme.codex)
            Divider().frame(height: 12)
            Button { viewport = viewport.transformed(scale: 0.5, now: clock) } label: {
                Image(systemName: "minus.magnifyingglass")
            }.disabled(viewport.duration >= QuotaViewport.maximum)
            Button { viewport = viewport.transformed(scale: 2, now: clock) } label: {
                Image(systemName: "plus.magnifyingglass")
            }.disabled(viewport.duration <= QuotaViewport.minimum)
            Button(L("回到最新")) { viewport.end = nil }.foregroundStyle(Theme.codex).disabled(viewport.end == nil)
        }
        .font(.system(size: Theme.fontSize(11), weight: .medium))
        .foregroundStyle(Theme.tSecondary).buttonStyle(.plain)
    }

    private func recoveryNotice(_ event: QuotaChangeEvent, start: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(seriesColor(for: event.window))
            VStack(alignment: .leading, spacing: 3) {
                Text(event.isFullRecovery ? L("最近回满") : L("最近回升"))
                    .font(.system(size: Theme.fontSize(10.5), weight: .semibold))
                    .foregroundStyle(Theme.tPrimary)
                Text("\(Self.eventTimeFormatter.string(from: event.timestamp)) · \(L(event.window)) · \(String(format: "%.0f%% → %.0f%%", event.previousRemaining, event.remaining))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tSecondary)
            }
            Spacer(minLength: 4)
            if event.timestamp < start {
                Button(L("查看曲线")) { select(.week) }
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(tool.tint)
            }
        }
        .padding(10)
        .background(tool.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// 每天用掉了周额度的多少个百分点（issue #85）。Codex 看周额度，Claude 看周 · 全部。
    @ViewBuilder
    private func dailyConsumptionSection(_ daily: [QuotaDailyConsumption]) -> some View {
        let window = tool.weeklyWindow
        let rows = Array(daily.filter { $0.window == window }.prefix(7))
        if !rows.isEmpty {
            QuotaDailyConsumptionView(rows: rows, tint: seriesColor(for: window))
        }
    }

    private var footnote: some View {
        Text(span.showsDailyTokens
             ? L("长跨度画的是每日真实 token 消耗，已合并所有设备的账本（CLI 清理旧日志也不缩水）；额度百分比快照只保留 7 天，画不了这么长。")
             : L("额度属于本机账号/窗口；日小计仅累积同日同周期有效读数的已观测下降，采样缺口标「约」，跨日差额不分配日期。回升不抵扣；模型活动仅表示时间关联，并非官方逐模型扣费明细。"))
            .font(.system(size: Theme.fontSize(9.5)))
            .foregroundStyle(Theme.tTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 额度周期消耗

    private var cycleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            cycleHeader
            if let stats = codexCredits, cycleTool == nil || visibleCycleTools.contains("codex") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Codex 积分")).font(.system(size: Theme.fontSize(12), weight: .semibold))
                        .foregroundStyle(Theme.tPrimary)
                    CodexCreditRow(stats: stats)
                }
            }
            if detail.payload == nil {
                Card(tint: Theme.codex) { cyclePlaceholder(L("正在读取额度周期…")) }
            } else if visibleCycleTools.isEmpty {
                Card(tint: Theme.codex) {
                    cyclePlaceholder(L("所有订阅的额度重置时间都拿不到，定位不了周期"))
                }
            } else {
                ForEach(visibleCycleTools, id: \.self) { tool in
                    cycleGroup(tool)
                }
            }
            if cycleTool == nil {
                ForEach(missingTools, id: \.self) { tool in
                    Text(missingHint(tool))
                        .font(.system(size: Theme.fontSize(9)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var cycleHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("一个额度周期用了多少"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                    .foregroundStyle(Theme.tPrimary)
                Text(cycleSubtitle)
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            if cycleTools.count > 1 {
                Picker("", selection: $cycleTool) {
                    Text(L("全部")).tag(String?.none)
                    ForEach(cycleTools, id: \.self) { tool in
                        Text(cycleName(tool)).tag(String?.some(tool))
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: CGFloat(54 * (cycleTools.count + 1) + 24))
                .controlSize(.mini)
            }
        }
    }

    private var cycleSubtitle: String {
        var text = L("从上次额度回满算到下次回满")
        if let devices = detail.payload?.devices, devices.count > 1 {
            text += L(" · %@ 台设备已合并", devices.count)
        }
        // 首屏是上次落盘的缓存,刷新完会自己变,标出来免得误当成实时值。
        if detail.refreshing && detail.payload != nil {
            text += L(" · 更新中")
        }
        return text
    }

    /// 一个 harness 一块:当前周期和历史周期共用同一张卡片。
    @ViewBuilder
    private func cycleGroup(_ tool: String) -> some View {
        let past = completedCycles(tool)
        if let cycle = currentCycle(tool) {
            Card(tint: cycleTint(tool)) {
                VStack(alignment: .leading, spacing: 12) {
                    cycleCard(cycle)
                    if !past.isEmpty {
                        Divider()
                            .overlay(cycleTint(tool).opacity(0.18))
                        completedCyclesSection(tool, past, compactTitle: true)
                    }
                }
            }
        } else if !past.isEmpty {
            Card(tint: cycleTint(tool)) {
                completedCyclesSection(tool, past, compactTitle: false)
            }
        }
    }

    /// 拿不到额度读数的工具 —— 周期切不出来,得告诉用户怎么把它找回来。
    private var missingTools: [String] {
        detail.payload?.missing ?? []
    }

    private func missingHint(_ tool: String) -> String {
        switch tool {
        case "claude":
            return L("Claude Code 还没有周额度卡片：可打开 Claude Desktop 的 Usage 页面，")
                + L("或在设置的「隐私与额度」开启 Claude Code CLI 额度查询。")
        case "grok":
            return L("Grok 还没有额度卡片：登录一次 grok.com 让 Tokei 抓到额度读数。")
        default:
            return L("Codex 还没有周额度卡片：跑一次 codex 让它刷新额度读数。")
        }
    }

    private func cycleCard(_ cycle: QuotaCycle) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(cycle.isMonthly ? L("%@ 月额度", cycleName(cycle.tool))
                     : L("%@ 周额度", cycleName(cycle.tool)))
                    .font(.system(size: Theme.fontSize(12), weight: .bold))
                    .foregroundStyle(cycleTint(cycle.tool))
                Spacer()
                Text(L("%@ 后回满", Fmt.countdown(cycle.end)))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if let used = cycle.used_pct {
                cycleProgress(used, tint: cycleTint(cycle.tool))
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("这个周期已经用了"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text((cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens))
                            .font(.system(size: Theme.fontSize(25), weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.tPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text("tokens")
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                    }
                    HStack(spacing: 6) {
                        if let cost = cycle.costLabel {
                            Text("≈ \(cost)")
                                .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tSecondary)
                                .help(L("按 API 价估算；缺少完整明细时，周期首尾按 token 占比分摊"))
                        }
                        Text(Fmt.grouped(cycle.tokens))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                    }
                }
                Spacer()
                if let projected = cycle.projectedTotal {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(L("用满额度约"))
                            .font(.system(size: Theme.fontSize(9.5)))
                            .foregroundStyle(Theme.tTertiary)
                        Text(Fmt.human(projected))
                            .font(.system(size: Theme.fontSize(17), weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.tSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if let projectedCost = cycle.projectedCost {
                            Text(String(format: "≈ $%.0f", projectedCost))
                                .font(.system(size: Theme.fontSize(10), design: .monospaced))
                                .foregroundStyle(Theme.tTertiary)
                        }
                    }
                } else if cycle.current {
                    Text(cycle.used_pct.map { $0 < QuotaCycle.minimumUsage ? L("用到 3% 后显示") : L("等待本周期用量") }
                         ?? L("等待有效额度读数"))
                        .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                }
            }
            if cycle.deviceBreakdown.count > 1 {
                Text(cycle.deviceBreakdown
                        .map { "\(L10n.data($0.name)) \(Fmt.human($0.tokens))" }
                        .joined(separator: "  ·  "))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private func cycleProgress(_ used: Double, tint: Color) -> some View {
        HStack(spacing: 8) {
            GeometryReader { geometry in
                let ratio = min(max(used, 0), 100) / 100
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(tint.opacity(0.85))
                        .frame(width: geometry.size.width * ratio)
                }
            }
            .frame(height: 7)
            Text(L("已用 %@%%", String(format: "%.0f", used)))
                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 62, alignment: .trailing)
        }
    }

    private func completedCyclesSection(
        _ tool: String,
        _ cycles: [QuotaCycle],
        compactTitle: Bool
    ) -> some View {
        let peak = max(cycles.map(\.tokens).max() ?? 1, 1)
        let uneven = cycles.contains { !$0.isMonthly && $0.durationDays < 6.5 }
        let expanded = expandedCycleHistory.contains(tool)
        let regular = cycles.filter { !$0.isEmptyShortWeek }
        let emptyCount = cycles.count - regular.count
        let listed = showEmptyShortWeeks ? cycles : regular
        let visibleCycles = expanded ? listed : Array(listed.prefix(Self.collapsedCycleLimit))
        let hiddenCount = max(0, listed.count - Self.collapsedCycleLimit)
        return VStack(alignment: .leading, spacing: 6) {
            Text(compactTitle ? L("过去几个周期") : L("%@ 过去几个周期", cycleName(tool)))
                .font(.system(size: Theme.fontSize(11), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
            if uneven {
                Text(L("不足 7 天表示周期边界发生了提前调整，不一定代表额度已回满；长度不同不能直接比较。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(visibleCycles) { cycle in
                HStack(spacing: 8) {
                    Text("\(Fmt.day(cycle.start)) → \(Fmt.day(cycle.end))")
                        .help("\(Fmt.localTime(cycle.start)) → \(Fmt.localTime(cycle.end))")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 92, alignment: .leading)
                    Text(cycle.durationDays < 1
                         ? Fmt.duration(max(0, cycle.end - cycle.start) * 1000)
                         : L("%@天", String(format: "%.1f", cycle.durationDays)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: 38, alignment: .trailing)
                    GeometryReader { geometry in
                        Capsule()
                            .fill(cycleTint(tool).opacity(0.55))
                            .frame(
                                width: geometry.size.width
                                    * CGFloat(cycle.tokens) / CGFloat(peak)
                            )
                    }
                    .frame(height: 7)
                    Text((cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.tSecondary)
                        .frame(width: 52, alignment: .trailing)
                    Text(cycle.costLabel.map { "≈ \($0)" } ?? "—")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .frame(width: 66, alignment: .trailing)
                        .minimumScaleFactor(0.7)
                        .help(cycle.costLabel.map { L("这个周期约花了 %@", $0) } ?? "")
                    // 按最宽的「用到100%」留列宽：译文（使用率 100%）更长，写死 52 会截成「…」
                    ZStack(alignment: .trailing) {
                        Text(L("用到%@%%", "100")).hidden()
                        Text(cycle.used_pct.map { L("用到%@%%", String(format: "%.0f", $0)) } ?? "—")
                    }
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 52, alignment: .trailing)
                }
            }
            if emptyCount > 0 {
                Button {
                    showEmptyShortWeeks.toggle()
                    if showEmptyShortWeeks { expandedCycleHistory.insert(tool) }
                } label: {
                    Label(showEmptyShortWeeks ? L("隐藏无消耗的短周期") : L("显示 %@ 个无消耗的短周期", emptyCount),
                          systemImage: showEmptyShortWeeks ? "eye.slash" : "eye")
                }
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                .foregroundStyle(cycleTint(tool))
                .buttonStyle(.plain)
            }
            if hiddenCount > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if expanded {
                            expandedCycleHistory.remove(tool)
                        } else {
                            expandedCycleHistory.insert(tool)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        Text(expanded ? L("收起更早周期") : L("查看更早的 %@ 个周期", hiddenCount))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                    .foregroundStyle(cycleTint(tool).opacity(0.9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }

    private func cycleName(_ tool: String) -> String {
        switch tool {
        case "claude": return "Claude Code"
        case "grok": return "Grok"
        default: return "Codex"
        }
    }

    private func cycleTint(_ tool: String) -> Color {
        switch tool {
        case "claude": return Theme.claude
        case "grok": return Theme.grok
        default: return Theme.codex
        }
    }

    private func cyclePlaceholder(_ text: String) -> some View {
        HStack {
            Spacer()
            Text(text)
                .font(.system(size: Theme.fontSize(11)))
                .foregroundStyle(Theme.tTertiary)
            Spacer()
        }
        .frame(height: 58)
    }

    // MARK: - 长跨度每日消耗

    private var dailyTokensSection: some View {
        let points = recentDailyPoints
        let claude = points.reduce(0) { $0 + $1.c }
        let codex = points.reduce(0) { $0 + $1.x }
        let grok = points.reduce(0) { $0 + $1.g }
        return Card(tint: Theme.codex) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    dailyStat("Claude Code", claude, Theme.claude)
                    dailyStat("Codex", codex, Theme.codex)
                    dailyStat("Grok", grok, Theme.grok)
                    dailyStat(L("合计"), claude + codex + grok, Theme.tPrimary)
                }
                if points.isEmpty {
                    dailyEmpty
                } else {
                    QuotaDailyChart(points: points)
                }
            }
        }
    }

    private var recentDailyPoints: [QuotaDailyPoint] {
        // 账本只存有用量的日子,按行数取后 N 条会跨出区间,必须按日期截断。
        let cutoff = Calendar.current.date(
            byAdding: .day, value: -(span.days - 1), to: Date()
        ) ?? Date()
        let key = Self.dayKeyFormatter.string(from: cutoff)
        return (detail.payload?.daily ?? []).filter { $0.d >= key }
    }

    private func dailyStat(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(19), weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(Fmt.grouped(tokens))
                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dailyEmpty: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(Theme.codex.opacity(0.8))
            Text(L("账本里还没有这个区间的用量"))
                .font(.system(size: Theme.fontSize(12), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("额度轨迹"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                    .foregroundStyle(Theme.tPrimary)
                Text(span.showsDailyTokens ? L("按天聚合 · 真实 token 消耗") :
                     (viewport.duration > 3600 ? L("平滑趋势 · 悬停看实测") : L("按分钟聚合 · 剩余额度")))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            if !span.showsDailyTokens {
                HStack(spacing: 2) {
                    ForEach(QuotaHistoryTool.allCases) { option in
                        Button { tool = option } label: {
                            Text(option.rawValue).font(.system(size: Theme.fontSize(10.5), weight: .medium))
                                .foregroundStyle(tool == option ? Theme.tPrimary : Theme.tSecondary)
                                .padding(.horizontal, 6).frame(height: 23)
                                .background(tool == option ? tool.tint.opacity(0.26) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(2).background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 2) {
                ForEach(QuotaHistorySpan.allCases) { preset in
                    let active = viewport.duration == Double(preset.rawValue * 3600)
                    Button { select(preset) } label: {
                        Text(preset.label).font(.system(size: Theme.fontSize(10.5), weight: .semibold))
                            .foregroundStyle(active ? Theme.tPrimary : Theme.tSecondary)
                            .frame(width: 33, height: 23)
                            .background(active ? tool.tint.opacity(0.26) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(2).background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func summary(_ projection: QuotaHistoryProjection, rate: QuotaConsumptionRate) -> some View {
        return HStack(spacing: 13) {
            ForEach(projection.windowNames, id: \.self) { window in
                let stale = projection.latestReadingAt[window].map {
                    clock.timeIntervalSince1970 - Double($0) > 360
                } ?? true
                quotaSummary(
                    title: (viewport.end != nil ? L("区间末") + " · " : stale ? L("上次读数") + " · " : "") + summaryTitle(for: window),
                    value: projection.latestValues[window],
                    tint: seriesColor(for: window)
                )
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("采样点"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
                Text("\(projection.hoverSamples.count)")
                    .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.tPrimary)
            }
            Spacer()
            if viewport.end == nil {
                consumptionRateSummary(rate)
            }
            if tool == .codex, let largest = projection.dropEvents.max(by: { $0.drop < $1.drop }) {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(L("最大区间下降"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                    Text(String(format: "-%.1f%% / %dmin", largest.drop, largest.durationMinutes))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                        .foregroundStyle(seriesColor(for: largest.window))
                }
            }
        }
    }

    private func consumptionRateSummary(_ rate: QuotaConsumptionRate) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(L("周额度 · 近 6 小时平均消耗"))
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
            switch rate {
            case let .available(perHour, consumed, start, end):
                Text(L("%@ 个百分点/小时", String(format: "%.1f", perHour)))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(seriesColor(for: tool.weeklyWindow)) // l10n-ignore
                    .help(L("%@ → %@；按有效读数间的实际时长计算，包含空闲时间。", start.formatted(.dateTime.month().day().hour().minute()), end.formatted(.dateTime.month().day().hour().minute())))
                Text(L("累计消耗 %@ 个百分点", String(format: "%.1f", consumed)))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            case let .estimated(perHour, consumed, seconds):
                Text(L("约 %@ 个百分点/小时", String(format: "%.1f", perHour)))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(seriesColor(for: tool.weeklyWindow)) // l10n-ignore
                    .help(L("累计消耗 %@ 个百分点", String(format: "%.1f", consumed)))
                Text(L("有效观测 %@ 分钟", String(format: "%.1f", Double(seconds) / 60)))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            case let .unavailable(reason):
                Text(L("暂无法计算"))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                Text(L(reason))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
    }

    private func quotaSummary(title: String, value: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
            Text(value.map { String(format: "%.1f%%", $0) } ?? "—")
                .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                .foregroundStyle(value.map { $0 <= 15 ? Color.red : tint } ?? Theme.tTertiary)
        }
    }

    private func quotaChart(_ frame: QuotaHistoryFrame) -> some View {
        QuotaHistoryChart(
            projection: frame.projection,
            start: frame.start,
            end: frame.now,
            span: span,
            navigation: $viewport, referenceTime: clock,
            colors: Dictionary(
                uniqueKeysWithValues: frame.projection.windowNames.map {
                    ($0, seriesColor(for: $0))
                }
            )
        )
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(tool.tint.opacity(0.8))
            Text(L("正在开始记录额度轨迹"))
                .font(.system(size: Theme.fontSize(12), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
            Text(L("Tokei 每 30 秒刷新，曲线按分钟聚合。保持应用运行后，这里会逐步出现数据。"))
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private func changesSection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("最近额度变化"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Theme.tPrimary)
            if projection.changeEvents.isEmpty {
                Text(L("当前时间范围内还没有检测到明显额度变化"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
            } else {
                ForEach(Array(projection.changeEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        Text((viewport.duration > 86400 || viewport.end != nil ? Self.eventTimeFormatter : Self.timeFormatter)
                            .string(from: event.timestamp))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: viewport.duration > 86400 || viewport.end != nil ? 78 : 40, alignment: .leading)
                        // 列宽按这个工具最长的窗口名来定：中文 42 点够用，
                        // 译文（Semaine · Fable）会折成两行，各行也要对齐。
                        ZStack(alignment: .leading) {
                            ForEach(tool.windowNames, id: \.self) { Text(L($0)).hidden() }
                            Text(L(event.window))
                                .foregroundStyle(tool.tint)
                        }
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 42, alignment: .leading)
                        Text(String(format: "%+.1f%%", event.change))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(event.isRecovery ? seriesColor(for: event.window) : Theme.tPrimary)
                            .frame(width: 62, alignment: .trailing)
                        Text(event.isRecovery
                             ? (event.isFullRecovery ? L("回满") : L("回升"))
                             : L("%@ 分钟", event.durationMinutes))
                            .font(.system(size: Theme.fontSize(9.5)))
                            .foregroundStyle(Theme.tTertiary)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activitySection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("模型活动标记"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Theme.tPrimary)
            if projection.activityEvents.isEmpty {
                Text(L("尚未检测到该工具的模型 token 增量"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
            } else {
                ForEach(Array(projection.activityEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        Text(Self.eventTimeFormatter.string(
                            from: Date(timeIntervalSince1970: TimeInterval(event.timestamp))
                        ))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 86, alignment: .leading)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activityText(_ activity: [QuotaModelActivity]) -> some View {
        Text(activity.map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }.joined(separator: " · "))
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .foregroundStyle(Theme.tSecondary)
            .lineLimit(1)
    }

    private func makeFrame() -> QuotaHistoryFrame {
        let range = viewport.bounds(now: clock)
        let start = range.lowerBound
        let now = range.upperBound
        // Only the chart bounds are rounded to the minute, never observation timestamps.
        let analysis = QuotaTrendCache.shared.analysis(points: history.points, tool: tool)
        return QuotaHistoryFrame(
            now: now,
            start: start,
            projection: QuotaHistoryProjection(
                points: history.chartPoints(from: start, through: now),
                tool: tool
            ),
            latestRecovery: expandedEvents && viewport.end == nil ? QuotaHistoryProjection.latestRecovery(from: history.points, tool: tool) : nil,
            rate: analysis.rate,
            daily: analysis.daily
        )
    }

    private func seriesColor(for window: String) -> Color {
        switch (tool, window) {
        case (.claude, "5 小时"): // l10n-ignore
            return Color(red: 1.00, green: 0.43, blue: 0.28)
        case (.claude, "周 · 全部"): // l10n-ignore
            return Color(red: 0.66, green: 0.55, blue: 1.00)
        case (.claude, "周 · Fable"): // l10n-ignore
            return Color(red: 1.00, green: 0.72, blue: 0.16)
        case (.gemini, "5 小时"): return .mint // l10n-ignore
        case (.codex, "周"): // l10n-ignore
            return Theme.codex
        default:
            return tool.tint
        }
    }

    private func summaryTitle(for window: String) -> String {
        window == "5 小时" ? L("5h 剩余") : L("%@剩余", L(window)) // l10n-ignore
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    private static let eventTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// 长跨度下画每日真实 token 消耗:额度% 快照只保留 7 天,月/年区间没有曲线可画。
private struct QuotaDailyChart: View {
    let points: [QuotaDailyPoint]

    @State private var hover: QuotaDailyPoint?

    private struct Bar: Identifiable {
        var id: String { "\(day.timeIntervalSince1970)-\(tool)" }
        var day: Date
        var tool: String
        var tokens: Int
    }

    private var bars: [Bar] {
        points.flatMap { point -> [Bar] in
            guard let day = Self.dayFormatter.date(from: point.d) else { return [] }
            return [
                Bar(day: day, tool: "Claude Code", tokens: point.c),
                Bar(day: day, tool: "Codex", tokens: point.x),
                Bar(day: day, tool: "Grok", tokens: point.g),
            ]
        }
    }

    var body: some View {
        Chart(bars) { bar in
            BarMark(
                x: .value(L("日期"), bar.day, unit: .day),
                y: .value("Token", bar.tokens)
            )
            .foregroundStyle(by: .value(L("工具"), bar.tool))
        }
        .chartForegroundStyleScale(
            domain: ["Claude Code", "Codex", "Grok"],
            range: [Theme.claude, Theme.codex, Theme.grok]
        )
        .chartLegend(position: .top, alignment: .trailing, spacing: 10)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: axisStrideDays)) { _ in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(Fmt.human(tokens))
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            }
        }
        .frame(height: 235)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = geometry[proxy.plotAreaFrame]
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard plot.contains(location),
                                  let date: Date = proxy.value(atX: location.x - plot.minX)
                            else {
                                hover = nil
                                return
                            }
                            hover = nearestPoint(to: date)
                        case .ended:
                            hover = nil
                        }
                    }
                if let hover {
                    hoverBubble(hover, plot: plot)
                }
            }
        }
    }

    private var axisStrideDays: Int {
        max(points.count / 8, 1)
    }

    private func nearestPoint(to date: Date) -> QuotaDailyPoint? {
        let key = Self.dayFormatter.string(from: date)
        return points.first { $0.d == key }
    }

    private func hoverBubble(_ point: QuotaDailyPoint, plot: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(point.d)
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tPrimary)
            hoverRow("Claude Code", point.c, Theme.claude)
            hoverRow("Codex", point.x, Theme.codex)
            hoverRow("Grok", point.g, Theme.grok)
            Text(L("合计 %@", Fmt.grouped(point.total)))
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(width: 150, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.96))
                .shadow(color: Color.black.opacity(0.32), radius: 5, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .offset(x: plot.minX + 6, y: plot.minY + 4)
        .allowsHitTesting(false)
    }

    private func hoverRow(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            Text(title)
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tSecondary)
            Spacer(minLength: 4)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tPrimary)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

private struct QuotaDailyConsumptionView: View {
    let rows: [QuotaDailyConsumption]
    let tint: Color
    @State private var showDetails = false

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    var body: some View {
        let largest = max(rows.map(\.consumed).max() ?? 0, 0.1)
        Card(tint: tint) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("每日额度消耗"))
                        .font(.system(size: Theme.fontSize(12), weight: .bold))
                        .foregroundStyle(Theme.tPrimary)
                    Spacer()
                    Text(L("最近 7 天 · 周额度"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        Text(dayLabel(row))
                            .font(.system(size: Theme.fontSize(10), design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                            .frame(width: 42, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule().fill(tint.opacity(0.10))
                            Capsule().fill(tint.opacity(row.isComplete ? 0.85 : 0.55))
                                .frame(width: proxy.size.width * CGFloat(row.consumed / largest))
                        }
                        .frame(height: 7)
                        Text(consumptionLabel(row))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(row.segments > 0 ? Theme.tPrimary : Theme.tTertiary)
                            .fixedSize()
                    }
                    .frame(height: 22)
                }
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(dayLabel(row)).foregroundStyle(Theme.tSecondary)
                                    Spacer(minLength: 8)
                                    Text(L("有效观测 %@ 次 · 可归属片段 %@ 段", row.observations, row.segments))
                                }
                                if row.refills > 0 {
                                    Text(L("周期切换 ×%@", row.refills))
                                }
                                if row.unassignedDrop > 0 {
                                    Text(L("跨日观测下降 %@ 个百分点，无法分配日期", String(format: "%.1f", row.unassignedDrop)))
                                }
                                if row.legacyReference > 0 {
                                    Text(L("旧快照参考：约 %@ 个百分点（未计入小计）", String(format: "%.1f", row.legacyReference)))
                                }
                            }
                        }
                    }
                    .padding(.top, 8)
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                } label: {
                    Text(L("观测详情"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tSecondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func dayLabel(_ row: QuotaDailyConsumption) -> String {
        Calendar.current.isDateInToday(row.dayStart) ? L("今天") : Self.dayFormatter.string(from: row.dayStart)
    }

    private func consumptionLabel(_ row: QuotaDailyConsumption) -> String {
        guard row.segments > 0 else { return L("等待有效观测") }
        let value = L("%@ 个百分点", String(format: "%.1f", row.consumed))
        return row.isComplete ? value : L("约 %@", value)
    }
}

/// Owns hover state so pointer movement redraws only the chart, not the parent
/// page and its complete history projection.
private struct QuotaHistoryChart: View {
    let projection: QuotaHistoryProjection
    let start: Date
    let end: Date
    let span: QuotaHistorySpan
    var navigation: Binding<QuotaViewport>? = nil
    var referenceTime: Date? = nil
    @State private var pointer = QuotaPointer()
    let colors: [String: Color]

    @State private var hover: (sample: QuotaHoverSample, x: CGFloat)?

    private var axisTicks: [Date] {
        let seconds = end.timeIntervalSince(start)
        let step = [900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 432000, 604800]
            .first { Double($0) * 6 >= seconds } ?? 604800
        let origin = Calendar.current.startOfDay(for: start)
        let first = ceil(start.timeIntervalSince(origin) / Double(step)) * Double(step)
        // Leave enough room for the rightmost date label instead of showing an ellipsis.
        return stride(from: first, through: end.timeIntervalSince(origin) - seconds * 0.07, by: Double(step)).map {
            origin.addingTimeInterval($0)
        }
    }

    private var verticalRange: ClosedRange<Double> {
        let values = projection.lineData.map(\.remaining)
        guard let low = values.min(), let high = values.max(), high - low < 40 else { return 0...100 }
        let lower = max(0, min(90, floor((low - 2) / 5) * 5))
        return lower...min(100, max(lower + 10, ceil((high + 2) / 5) * 5))
    }

    var body: some View {
        let recoveryIDs = Set(projection.recoveryEvents.map(\.id))
        let duration = end.timeIntervalSince(start)
        let yRange = verticalRange
        let extent = yRange.upperBound - yRange.lowerBound
        let interval = extent > 50 ? 25 : (extent > 25 ? 10 : 5)
        let ticks = Array(stride(from: Int(yRange.lowerBound), through: Int(yRange.upperBound), by: interval))
        Chart {
            ForEach(projection.trendLine(duration: duration)) { item in
                LineMark(
                    x: .value(L("时间"), item.timestamp),
                    y: .value(L("剩余额度"), item.remaining),
                    series: .value(L("额度窗口"), item.window + String(item.segment))
                )
                .foregroundStyle(by: .value(L("额度窗口"), L(item.window)))
                .interpolationMethod(duration > 3600 ? .monotone : .stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            ForEach(projection.markerData.filter { projection.latestDatumIDs.contains($0.id) || recoveryIDs.contains($0.id) }) { item in
                let isLatest = projection.latestDatumIDs.contains(item.id)
                let isRecovery = recoveryIDs.contains(item.id)
                PointMark(
                    x: .value(L("活动时间"), item.timestamp),
                    y: .value(L("活动额度"), item.remaining)
                )
                .foregroundStyle(by: .value(L("额度窗口"), L(item.window)))
                .symbol(isRecovery ? .diamond : .circle)
                .symbolSize(isRecovery ? 64 : (isLatest ? 16 : 8))
                .opacity(isRecovery || isLatest ? 1 : 0.62)
            }
            if let recovery = projection.recoveryEvents.first, end.timeIntervalSince(start) <= 7 * 86400 {
                RuleMark(x: .value(L("时间"), recovery.timestamp))
                    .foregroundStyle((colors[recovery.window] ?? Theme.codex).opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .center) {
                        Text(recovery.isFullRecovery ? L("回满") : L("回升"))
                            .font(.system(size: Theme.fontSize(9), weight: .semibold))
                            .foregroundStyle(colors[recovery.window] ?? Theme.codex)
                    }
            }
        }
        .transaction { $0.animation = nil }
        .chartXScale(domain: start ... end, range: .plotDimension(padding: 0))
        .chartYScale(domain: yRange, range: .plotDimension(padding: 8))
        // 图例显示译名；颜色仍按数据里的窗口标识取，两边同一个顺序对上。
        .chartForegroundStyleScale(
            domain: projection.windowNames.map { L($0) },
            range: projection.windowNames.map { colors[$0] ?? Theme.claude }
        )
        .chartLegend(position: .top, alignment: .trailing, spacing: 10)
        .chartLegend(projection.windowNames.count == 1 ? .hidden : .visible)
        .chartXAxis {
            AxisMarks(values: axisTicks) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisTick().foregroundStyle(Color.white.opacity(0.18))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        if end.timeIntervalSince(start) >= 3 * 86400 {
                            Text(date, format: .dateTime.month(.twoDigits).day(.twoDigits))
                        } else if end.timeIntervalSince(start) > 86400 {
                            Text(date, format: .dateTime.day(.twoDigits).hour().minute())
                        } else {
                            Text(date, format: .dateTime.hour().minute())
                        }
                    }
                }
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text("\(number)%")
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            }
        }
        .frame(height: 200)
        .onChange(of: start) { _ in hover = nil }
        .onChange(of: projection.windowNames) { _ in hover = nil }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = geometry[proxy.plotAreaFrame]
                ForEach(projection.windowNames, id: \.self) { window in
                    Path { path in
                        for gap in projection.gaps where gap.from.window == window {
                            guard let x0 = proxy.position(forX: gap.from.timestamp),
                                  let x1 = proxy.position(forX: gap.to.timestamp),
                                  let y0 = proxy.position(forY: gap.from.remaining),
                                  let y1 = proxy.position(forY: gap.to.remaining) else { continue }
                            path.move(to: CGPoint(x: plot.minX + x0, y: plot.minY + y0))
                            path.addLine(to: CGPoint(x: plot.minX + x1, y: plot.minY + y1))
                        }
                    }
                    .stroke((colors[window] ?? Theme.codex).opacity(0.55),
                            style: StrokeStyle(lineWidth: 1.35, lineCap: .round, dash: [4, 3]))
                    .allowsHitTesting(false)
                }
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            pointer.fraction = plot.contains(location) && plot.width > 0
                                ? (location.x - plot.minX) / plot.width : nil
                            guard plot.contains(location),
                                  let date: Date = proxy.value(atX: location.x - plot.minX),
                                  let sample = projection.nearestHoverSample(to: date),
                                  abs(sample.timestamp.timeIntervalSince(date)) <= 600,
                                  let x = proxy.position(forX: sample.timestamp)
                            else {
                                hover = nil
                                return
                            }
                            hover = (sample: sample, x: x + plot.minX)
                        case .ended:
                            pointer.fraction = nil
                            hover = nil
                        }
                    }
                if let navigation, let referenceTime, !OffscreenRender.suppressTips {
                    QuotaInputRegion(viewport: navigation, now: referenceTime, pointer: pointer)
                        .frame(width: plot.width, height: plot.height)
                        .position(x: plot.midX, y: plot.midY)
                        .allowsHitTesting(false)
                }
                if let hover {
                    hoverBubble(at: hover, plot: plot)
                }
            }
        }
    }

    @ViewBuilder
    private func hoverBubble(
        at hover: (sample: QuotaHoverSample, x: CGFloat),
        plot: CGRect
    ) -> some View {
        if !hover.sample.rows.isEmpty {
            let bubbleWidth: CGFloat = 154
            let rightmost = max(plot.minX, plot.maxX - bubbleWidth)
            let anchor = min(
                max(hover.x - bubbleWidth / 2, plot.minX),
                rightmost
            )
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 1, height: plot.height)
                    .position(x: hover.x, y: plot.midY)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.timeFormatter.string(from: hover.sample.timestamp))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tPrimary)
                    if hover.sample.fromCodexLog {
                        Text(L("Codex 日志补录")).font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.codex)
                    }
                    ForEach(hover.sample.rows) { row in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(colors[row.window] ?? Theme.claude)
                                .frame(width: 5, height: 5)
                            Text(L(row.window))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Theme.tSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(String(format: "%.1f%%", row.remaining))
                                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tPrimary)
                        }
                    }
                    if !hover.sample.activity.isEmpty {
                        Text(
                            hover.sample.activity
                                .map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }
                                .joined(separator: " · ")
                        )
                        .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(width: bubbleWidth, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.96))
                        .shadow(color: Color.black.opacity(0.32), radius: 5, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .offset(x: anchor, y: plot.minY + 4)
                .allowsHitTesting(false)
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
}

private final class QuotaPointer {
    var fraction: Double?
}

/// The host is inside a vertical SwiftUI ScrollView. Observe native events
/// before the enclosing scroll view or chart recognizers claim the gesture.
/// This monitor is local to Tokei and only handles the visible chart bounds.
private struct QuotaInputRegion: NSViewRepresentable {
    @Binding var viewport: QuotaViewport
    let now: Date

    let pointer: QuotaPointer

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        view.pointer = pointer
        view.binding = $viewport
        view.now = now
    }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.stop() }

    final class Region: NSView {
        var binding: Binding<QuotaViewport>?
        var now = Date()
        weak var pointer: QuotaPointer?
        private var anchor: Double?
        private var lastPinch = -Double.infinity
        private var monitor: Any?
        private var dragX: CGFloat?
        private var pending: QuotaViewport?
        private var work: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .magnify, .scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp
            ]) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            anchor = nil
            lastPinch = -Double.infinity
            work?.cancel()
            work = nil
            dragX = nil
            pending = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
                  event.window == nil || event.window === window,
                  let binding else { return false }
            let point = convert(event.window == nil
                ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow, from: nil)
            if event.type == .leftMouseUp {
                let captured = dragX != nil
                dragX = nil
                return captured
            }
            let width = max(1, bounds.width)
            let current = pending ?? binding.wrappedValue
            if event.type == .leftMouseDragged, let origin = dragX {
                dragX = point.x
                enqueue(current.transformed(shift: (origin - point.x) / width, now: now))
                return true
            }
            let time = ProcessInfo.processInfo.systemUptime
            let inside = bounds.contains(point) && visibleRect.contains(point)
            let continuing = event.type == .magnify && !event.phase.contains(.began)
                && anchor != nil && (!event.phase.isEmpty || time - lastPinch < 0.5)
            // Absorb interleaved and trailing trackpad deltas even at a plot edge.
            if event.type == .scrollWheel && time - lastPinch < 0.24 { return true }
            guard inside || continuing else { return false }
            switch event.type {
            case .magnify:
                // AppKit reports incremental deltas, not cumulative scale.
                let scale = exp(Double(event.magnification) * 1.8)
                if !continuing { anchor = pointer?.fraction ?? (point.x - bounds.minX) / width }
                lastPinch = time
                enqueue(current.transformed(scale: scale, anchor: anchor ?? 0.5, now: now))
                if !event.phase.intersection([.ended, .cancelled]).isEmpty { anchor = nil }
            case .scrollWheel:
                let dx = event.scrollingDeltaX
                // While over the plot, reserve two-finger input for the chart.
                // A vertical swipe elsewhere still scrolls the page.
                guard abs(dx) > abs(event.scrollingDeltaY) else { return true }
                let pixels = event.hasPreciseScrollingDeltas ? dx : dx * 12
                enqueue(current.transformed(shift: -pixels / width, now: now))
            case .leftMouseDown:
                dragX = point.x
                if event.clickCount == 2 { enqueue(QuotaViewport()) }
            default: return false
            }
            return true
        }

        // Account for every trackpad delta but render at most once per frame.
        private func enqueue(_ value: QuotaViewport) {
            pending = value
            guard work == nil else { return }
            let task = DispatchWorkItem { [weak self] in
                guard let self, let pending else { return }
                self.pending = nil
                self.work = nil
                if binding?.wrappedValue != pending { binding?.wrappedValue = pending }
            }
            work = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30, execute: task)
        }
    }
}
