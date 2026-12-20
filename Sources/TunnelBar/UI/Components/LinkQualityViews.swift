import AppKit
import SwiftUI

enum LinkQualityStyle {
    static func tint(for grade: LinkQualityGrade) -> Color {
        switch grade {
        case .good:
            return StatusPalette.connectedDot
        case .fair:
            return Color(nsColor: .systemOrange)
        case .poor:
            return Color(nsColor: .systemRed)
        case .icmpBlocked:
            return Color.primary.opacity(0.24)
        }
    }
}

struct LinkSignalBarsView: View {
    private static let barHeights: [CGFloat] = [3, 5, 7, 9]

    let grade: LinkQualityGrade
    let filledBars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<Self.barHeights.count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                    .fill(barColor(at: index))
                    .frame(width: 2, height: Self.barHeights[index])
            }
        }
        .frame(height: 9, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func barColor(at index: Int) -> Color {
        if grade == .icmpBlocked {
            return Color.primary.opacity(0.18)
        }
        if index < filledBars {
            return LinkQualityStyle.tint(for: grade)
        }
        return Color.primary.opacity(0.16)
    }
}

struct LinkSparklineView: View {
    let samples: [Double]
    let grade: LinkQualityGrade
    var height: CGFloat = 32

    var body: some View {
        let tint = LinkQualityStyle.tint(for: grade)

        Canvas { context, size in
            guard samples.count >= 2, size.width > 4, size.height > 4 else { return }

            let rawMin = samples.min() ?? 0
            let rawMax = samples.max() ?? 0
            let spread = max(0, rawMax - rawMin)
            let paddedSpan = max(spread * 2.0, max(rawMax * 0.18, 6.0))
            let midpoint = (rawMin + rawMax) * 0.5
            let lower = max(0.0, midpoint - paddedSpan * 0.5)
            let upper = lower + paddedSpan

            let horizontalPad: CGFloat = 4
            let topPad: CGFloat = 4
            let bottomPad: CGFloat = 4
            let usableWidth = size.width - horizontalPad * 2
            let usableHeight = size.height - topPad - bottomPad
            let stepX = usableWidth / CGFloat(samples.count - 1)

            let points: [CGPoint] = samples.enumerated().map { index, value in
                let x = horizontalPad + CGFloat(index) * stepX
                let normalized = (value - lower) / max(upper - lower, 0.001)
                let clamped = min(max(normalized, 0.0), 1.0)
                let y = topPad + (1.0 - CGFloat(clamped)) * usableHeight
                return CGPoint(x: x, y: y)
            }

            var linePath = Path()
            linePath.move(to: points[0])
            if points.count == 2 {
                linePath.addLine(to: points[1])
            } else {
                for index in 1..<points.count {
                    let previous = points[index - 1]
                    let current = points[index]
                    let mid = CGPoint(
                        x: (previous.x + current.x) * 0.5,
                        y: (previous.y + current.y) * 0.5
                    )
                    if index == 1 {
                        linePath.addLine(to: mid)
                    } else {
                        linePath.addQuadCurve(to: mid, control: previous)
                    }
                }
                if let last = points.last, let previous = points.dropLast().last {
                    linePath.addQuadCurve(to: last, control: previous)
                }
            }

            var areaPath = linePath
            if let last = points.last, let first = points.first {
                let baselineY = size.height - 1
                areaPath.addLine(to: CGPoint(x: last.x, y: baselineY))
                areaPath.addLine(to: CGPoint(x: first.x, y: baselineY))
                areaPath.closeSubpath()
            }

            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.16), tint.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: topPad),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )

            context.stroke(
                linePath,
                with: .color(tint),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )

            if let last = points.last {
                let dotRect = CGRect(x: last.x - 2.1, y: last.y - 2.1, width: 4.2, height: 4.2)
                context.fill(Path(ellipseIn: dotRect), with: .color(tint))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
