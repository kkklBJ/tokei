import Charts
import SwiftUI

struct CodexOutputRateView: View {
    @ObservedObject var store: Store
    @ObservedObject var repository: CodexOutputRateRepository

    init(store: Store) { self.store = store; self.repository = store.codexOutputRate }
    @State private var span: CodexOutputSpan = .today
    @State private var generation = true
    @State private var model = ""
    @State private var hover: CodexSpeedSample?

    private var payload: CodexOutputRatePayload? { repository.payloads[span.rawValue] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Codex 速度详情"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                Spacer()
                Picker(L("时间范围"), selection: $span) {
                    ForEach(CodexOutputSpan.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 232)
                .controlSize(.mini)
            }
            Card(tint: Theme.codex) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L("计时来源"), selection: $generation) {
                        Text(L("生成阶段速度")).tag(true)
                        Text(L("请求平均速度（含等待）")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 255)
                    if let payload, payload.ready {
                        let samples = payload.speeds(model: model, generation: generation)
                        summary(payload)
                        if !samples.isEmpty {
                            outputChart(samples, payload: payload)
                        } else {
                            placeholder(L("所选时段暂无有效速度样本；短回答或缺少可靠计时的请求不参与统计。"))
                        }
                        Text(L("时段输出 ") + Fmt.human(payload.totalOutput(model: model)) + L(" tokens（含推理）"))
                            .font(.system(size: Theme.fontSize(10), design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                        if model.isEmpty && payload.models.count > 1 && !samples.isEmpty {
                            modelComparison(payload)
                        }
                        if generation ? payload.generation_partial == true : payload.partial {
                            status(L("部分本机日志或计时信息暂不可用，当前仅统计可验证的样本。"))
                        }
                    } else if repository.failures.contains(span.rawValue) {
                        placeholder(L("输出速率暂不可用，将随下次用量刷新重试。"))
                    } else {
                        placeholder(payload == nil ? L("正在读取 Codex 输出…") : L("等待首次用量采集完成…"))
                    }
                    if payload != nil, repository.failures.contains(span.rawValue) {
                        status(L("更新暂不可用，当前显示上次数据。"))
                    }
                    status(generation
                           ? L("仅本机 · 以首个输出项到用量记录的时间估算，包含计入输出的推理 token。")
                           : L("仅本机 · 含思考与首 token 等待，排除可识别的外部工具等待；并非逐 token 生成速度。"))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { repository.load(span) }
        .onReceive(store.visibleUsageUpdates) { _ in repository.load(span, force: true) }
        .onChange(of: span) { _ in
            hover = nil
            repository.load(span)
        }
        .onChange(of: model) { _ in hover = nil }
        .onChange(of: generation) { _ in hover = nil }
        .onChange(of: payload?.end) { _ in hover = nil }
        .onChange(of: payload?.models) { models in
            if !model.isEmpty, let models, !models.contains(model) { model = "" }
            hover = nil
        }
    }

    private func summary(_ payload: CodexOutputRatePayload) -> some View {
        let value = payload.summary(model: model, generation: generation)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            if value.count > 0 {
                speedMetric(value)
            } else {
                Text(L("暂无有效速度样本"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer(minLength: 0)
            Picker(L("模型"), selection: $model) {
                Text(L("全部模型")).tag("")
                ForEach(payload.models, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            .controlSize(.mini)
        }
    }

    private func speedText(_ summary: CodexSpeedSummary) -> String {
        guard let speed = summary.perSecond else { return "—" }
        return speed.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func speedMetric(_ summary: CodexSpeedSummary) -> some View {
        (Text(generation ? L("生成阶段速度") + " " : L("请求平均速度 ")).foregroundColor(Theme.tSecondary)
            + Text(speedText(summary))
                .font(.system(size: Theme.fontSize(14), weight: .bold, design: .rounded))
                .foregroundColor(Theme.codex)
            + Text(L(" token/s · %@ 个有效样本 · %@", summary.count, summary.timingLabel)).foregroundColor(Theme.tSecondary))
        .font(.system(size: Theme.fontSize(10)))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .help(generation
              ? L("首个输出到结束的速度估算，来自 %@ 个有效请求，首字等待单独计入 TTFT。", summary.count)
              : L("全部输出（含思考）÷ 对应请求耗时之和，包含首 token 等待；轮次计时 %@ 个，日志推算 %@ 个。轮次计时仅用于完整且无工具等待的单请求轮次，日志推算存在边界误差。", summary.turnCount, summary.inferredCount))
    }

    private func modelComparison(_ payload: CodexOutputRatePayload) -> some View {
        return VStack(spacing: 4) {
            HStack {
                Text(L("模型"))
                Spacer()
                Text(L("token/s · 样本")).frame(width: 100, alignment: .trailing)
                Text(L("计时来源")).frame(width: 90, alignment: .trailing)
            }
            .foregroundStyle(Theme.tTertiary)
            ForEach(payload.models, id: \.self) { name in
                let value = payload.summary(model: name, generation: generation)
                HStack {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(value.count > 0 ? speedText(value) + " · \(value.count)" : "—")
                        .frame(width: 100, alignment: .trailing)
                    Text(value.timingLabel).frame(width: 90, alignment: .trailing)
                }
            }
        }
        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
    }

    private func outputChart(_ samples: [CodexSpeedSample], payload: CodexOutputRatePayload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if samples.contains(where: { $0.timing == .turn }) && samples.contains(where: { $0.timing == .inferred }) {
                HStack(spacing: 12) {
                    Label(L("轮次计时"), systemImage: "circle.fill").foregroundStyle(Theme.codex)
                    Label(L("日志推算"), systemImage: "triangle.fill").foregroundStyle(Theme.claude)
                }
                .font(.system(size: Theme.fontSize(9)))
            }
            requestChart(samples, payload: payload)
            if let hover { hoverLabel(hover) }
        }
        .font(.system(size: Theme.fontSize(10), design: .monospaced))
    }

    private func hoverLabel(_ sample: CodexSpeedSample) -> some View {
        let speed = sample.perSecond.formatted(.number.precision(.fractionLength(0...1)))
        let seconds = (Double(sample.milliseconds) / 1000).formatted(.number.precision(.fractionLength(0...1)))
        return Text(sample.date, format: .dateTime.hour().minute().second())
            + Text(" · " + sample.model + " · " + speed + " token/s · \(sample.tokens) tokens / " + seconds + "s · " + sample.timing.label)
    }

    private func sampleMarks(_ samples: [CodexSpeedSample]) -> some ChartContent {
        ForEach(samples) { point in
            PointMark(x: .value(L("完成时间"), point.date), y: .value("token/s", point.perSecond))
                .foregroundStyle(point.timing != .inferred ? Theme.codex : Theme.claude.opacity(0.7))
                .symbol(point.timing != .inferred ? BasicChartSymbolShape.circle : BasicChartSymbolShape.triangle)
        }
    }

    private func requestChart(_ samples: [CodexSpeedSample], payload: CodexOutputRatePayload) -> some View {
        let from = Date(timeIntervalSince1970: TimeInterval(payload.start))
        let to = Date(timeIntervalSince1970: TimeInterval(payload.end))
        let maximum = max(1, (samples.map(\.perSecond).max() ?? 1) * 1.1)
        return Chart {
            sampleMarks(samples)
            if let hover {
                RuleMark(x: .value(L("时间"), hover.date)).foregroundStyle(Theme.tTertiary)
            }
        }
        .transaction { $0.animation = nil }
        .chartXScale(domain: from...to)
        .chartYScale(domain: 0...maximum)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let speed = value.as(Double.self) {
                        Text(speed.formatted(.number.precision(.fractionLength(0...1))))
                    }
                }
            }
        }
        .frame(height: 150)
        .chartOverlay { proxy in hoverOverlay(proxy, samples: samples) }
    }

    private func hoverOverlay(_ proxy: ChartProxy, samples: [CodexSpeedSample]) -> some View {
        GeometryReader { geometry in
            let plot = geometry[proxy.plotAreaFrame]
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard plot.contains(location),
                              let date: Date = proxy.value(atX: location.x - plot.minX)
                        else { if hover != nil { hover = nil }; return }
                        let next = samples.min {
                            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                        }
                        if hover?.id != next?.id { hover = next }
                    case .ended: if hover != nil { hover = nil }
                    }
                }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.fontSize(10)))
            .foregroundStyle(Theme.tTertiary)
            .frame(maxWidth: .infinity, minHeight: 72)
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.fontSize(9.5)))
            .foregroundStyle(Theme.tTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
