import CodexUsageCore
import SwiftUI

struct QuotaHistoryCurve: View {
    let window: RateLimitWindow
    let series: QuotaSeries?

    var body: some View {
        if let reset = window.resetDate, let minutes = window.windowDurationMins, minutes > 0 {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let start = reset.addingTimeInterval(-Double(minutes) * 60)
                let end = max(reset, start.addingTimeInterval(1))
                let samples = (series?.samples ?? []).filter { $0.date >= start && $0.date <= min(context.date, reset) }
                    Canvas { drawing, size in
                        let inset: CGFloat = 3
                        let width = max(1, size.width - inset * 2)
                        let height = max(1, size.height - inset * 2)
                        let span = end.timeIntervalSince(start)
                        let position: (QuotaSample) -> CGPoint = { sample in
                            CGPoint(x: inset + width * CGFloat(sample.date.timeIntervalSince(start) / span),
                                    y: inset + height * CGFloat(1 - Double(sample.remainingPercent) / 100))
                        }
                        let pointAt: (Date, Double) -> CGPoint = { date, balance in
                            CGPoint(x: inset + width * CGFloat(date.timeIntervalSince(start) / span),
                                    y: inset + height * CGFloat(1 - balance / 100))
                        }
                        if let first = samples.first, first.date.timeIntervalSince(start) > 120 {
                            let missing = CGRect(x: inset, y: inset, width: max(0, position(first).x - inset), height: height)
                            drawing.fill(Path(missing), with: .color(.primary.opacity(0.035)))
                        }
                        for fraction in [0.0, 0.5, 1.0] {
                            var grid = Path()
                            let y = inset + height * fraction
                            grid.move(to: CGPoint(x: inset, y: y))
                            grid.addLine(to: CGPoint(x: inset + width, y: y))
                            drawing.stroke(grid, with: .color(.secondary.opacity(0.18)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        }
                        var path = Path()
                        let points = samples.map(position)
                        if let first = points.first {
                            path.move(to: first)
                            for index in 1..<points.count {
                                let previous = points[index - 1]
                                let point = points[index]
                                let offset = (point.x - previous.x) / 3
                                // Horizontal tangents join smoothly without overshooting quota values.
                                path.addCurve(to: point,
                                              control1: CGPoint(x: previous.x + offset, y: previous.y),
                                              control2: CGPoint(x: point.x - offset, y: point.y))
                            }
                        }
                        drawing.stroke(path, with: .color(.green), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))

                        if context.date >= start, context.date < reset,
                           let forecast = QuotaForecast(samples: samples, now: context.date) {
                            let nowPoint = pointAt(context.date, forecast.remainingAtStart)
                            // Carry the latest observed balance to now before projecting the fitted slope.
                            if let last = samples.last {
                                var connector = Path()
                                connector.move(to: position(last))
                                connector.addLine(to: nowPoint)
                                drawing.stroke(connector, with: .color(.green), lineWidth: 1)
                            }
                            var prediction = Path()
                            prediction.move(to: nowPoint)
                            if forecast.percentPerSecond != 0 {
                                let boundary = forecast.percentPerSecond < 0 ? 0.0 : 100.0
                                let seconds = (boundary - forecast.remainingAtStart) / forecast.percentPerSecond
                                let boundaryDate = context.date.addingTimeInterval(seconds)
                                if seconds > 0, boundaryDate < reset {
                                    prediction.addLine(to: pointAt(boundaryDate, boundary))
                                }
                            }
                            prediction.addLine(to: pointAt(reset, forecast.remaining(at: reset)))
                            drawing.stroke(prediction, with: .color(.blue.opacity(0.8)),
                                           style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 3]))
                        }


                    }
                    .frame(height: 58)
                    .overlay {
                        GeometryReader { geometry in
                            if context.date >= start, context.date < reset,
                               let forecast = QuotaForecast(samples: samples, now: context.date),
                               forecast.percentPerSecond < 0, forecast.remainingAtStart > 0 {
                                let exhaustedAt = context.date.addingTimeInterval(-forecast.remainingAtStart / forecast.percentPerSecond)
                                if exhaustedAt <= reset {
                                    let x = 3 + max(1, geometry.size.width - 6)
                                        * CGFloat(exhaustedAt.timeIntervalSince(start) / end.timeIntervalSince(start))
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 4, height: 4)
                                        .position(x: x, y: geometry.size.height - 3)
                                        .zIndex(1)
                                }
                            }
                            if context.date >= start, context.date < reset, let last = samples.last {
                                let x = 3 + max(1, geometry.size.width - 6)
                                    * CGFloat(context.date.timeIntervalSince(start) / end.timeIntervalSince(start))
                                let y = 3 + max(1, geometry.size.height - 6)
                                    * CGFloat(1 - Double(last.remainingPercent) / 100)
                                Circle()
                                    .fill(Color(red: 0.55, green: 0.12, blue: 0.16))
                                    .frame(width: 4, height: 4)
                                    .position(x: x, y: y)
                                    .zIndex(1)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .accessibilityLabel("本额度周期的剩余百分比曲线")
                    .accessibilityValue(samples.last.map { "最近记录剩余 \($0.remainingPercent)%，共 \(samples.count) 个记录点" } ?? "尚无历史记录")

            }
        }
    }

}
