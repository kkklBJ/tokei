import Charts
import SwiftUI

struct DailyTokenHistoryView: View {
    @ObservedObject var store: Store
    @ObservedObject private var repository = DashboardRepository.shared
    @AppStorage("dailyTokenHistoryDays") private var days = 30
    @State private var hover: DailyTokenDay?
    @State private var showDailyList = false

    private var points: [DailyTokenDay] {
        store.dailyTokenDays(local: repository.payload(for: .all)?.daily ?? [], count: days)
    }

    var body: some View {
        let points = self.points
        let total = points.reduce(0) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("每日 token 消耗"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                Spacer()
                Picker(L("时间范围"), selection: $days) {
                    Text(L("近 7 天")).tag(7)
                    Text(L("近 30 天")).tag(30)
                    Text(L("近一年")).tag(365)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 216)
                .controlSize(.mini)
            }
            Card(tint: Theme.codex) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Fmt.human(total) + " tokens")
                            .font(.system(size: Theme.fontSize(22), weight: .bold, design: .rounded))
                        Text(L("日均 ") + Fmt.human(total / max(points.count, 1)))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                        Spacer()
                        if let hover {
                            Text(hover.key + " · " + Fmt.human(hover.tokens))
                                .font(.system(size: Theme.fontSize(10), design: .monospaced))
                                .foregroundStyle(Theme.codex)
                        }
                    }
                    if repository.payload(for: .all) == nil {
                        Text(L("每日用量读取中；暂不可用时会随下一次用量刷新重试。"))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        tokenChart(points)
                        DisclosureGroup(L("逐日明细"), isExpanded: $showDailyList) {
                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(points.reversed()) { point in
                                        HStack {
                                            Text(point.key)
                                            Spacer()
                                            Text(Fmt.grouped(point.tokens) + " tokens")
                                        }
                                    }
                                }
                                .font(.system(size: Theme.fontSize(10), design: .monospaced))
                                .padding(.top, 6)
                            }
                            .frame(height: CGFloat(min(points.count, 8)) * 22)
                        }
                        .font(.system(size: Theme.fontSize(10)))
                        .foregroundStyle(Theme.tSecondary)
                    }
                }
            }
            let dates = (repository.payload(for: .all)?.daily ?? []).map(\.date)
            if let first = dates.min(), let last = dates.max() {
                Text(L("本机已记录日期：%@ — %@", first, last))
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            } else {
                Text(L("尚无已记录日期"))
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            }
            Text(store.syncEnabled && store.showAllDevices
                 ? L("全部工具 · 本机与已同步设备；仅反映已记录范围，补零日期不表示已完整采集。")
                 : L("全部工具 · 仅本机；仅反映已记录范围，补零日期不表示已完整采集。"))
                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
        }
        .onAppear { if !store.isOffline { repository.load(.all) } }
        .onReceive(store.visibleUsageUpdates) { _ in repository.load(.all, force: true) }
        .onChange(of: days) { _ in hover = nil }
    }

    private func tokenChart(_ points: [DailyTokenDay]) -> some View {
        Chart(points) { point in
            BarMark(x: .value(L("日期"), point.date, unit: .day), y: .value("Token", point.tokens))
                .foregroundStyle(Theme.codex.gradient)
            if hover?.key == point.key {
                RuleMark(x: .value(L("日期"), point.date, unit: .day))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
        .transaction { $0.animation = nil }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: max(days / 6, 1))) { _ in
                AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let tokens = value.as(Int.self) { Text(Fmt.human(tokens)) }
                }
            }
        }
        .frame(height: 180)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = geometry[proxy.plotAreaFrame]
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard plot.contains(location),
                                  let date: Date = proxy.value(atX: location.x - plot.minX)
                            else { if hover != nil { hover = nil }; return }
                            let next = points.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
                            if hover?.key != next?.key { hover = next }
                        case .ended: if hover != nil { hover = nil }
                        }
                    }
            }
        }
    }
}

extension Store {
    func dailyTokenDays(local: [DailyCost], count: Int) -> [DailyTokenDay] {
        var totals: [String: Int] = [:]
        let remote = syncEnabled && showAllDevices
            ? peers.flatMap { $0.dashboard?.daily ?? [] } : []
        for day in local + remote {
            totals[day.date, default: 0] += day.tokens
        }
        return DailyTokenSeries.make(totals: totals, days: count)
    }

}
