//
//  CNSBodyGauge.swift
//  StrainFitnessTracker
//
//  CNS score shown as a body whose nervous system lights up from the feet towards the
//  brain as the score rises, with a matching level bar.
//

import SwiftUI

struct CNSBodyGauge: View {
    let score: Double?
    let color: Color

    @State private var shownFraction: Double = 0

    private var targetFraction: Double { min(max((score ?? 0) / 100, 0), 1) }

    var body: some View {
        CNSBodyCanvas(fraction: shownFraction, score: score, color: color)
            .onAppear {
                withAnimation(.easeOut(duration: 1.1)) { shownFraction = targetFraction }
            }
            .onChange(of: score) { _, _ in
                withAnimation(.easeOut(duration: 0.8)) { shownFraction = targetFraction }
            }
            .accessibilityElement()
            .accessibilityLabel("CNS readiness")
            .accessibilityValue(score.map { "\(Int($0.rounded())) out of 100" } ?? "No data")
    }
}

/// Animatable so the light level sweeps up smoothly.
private struct CNSBodyCanvas: View, Animatable {
    var fraction: Double
    let score: Double?
    let color: Color

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    // Design space: figure 0–200 wide, bar at x 236, label to its right; 400 tall
    private static let designSize = CGSize(width: 320, height: 400)
    private static let figureTop: CGFloat = 12
    private static let figureBottom: CGFloat = 394
    private static let barX: CGFloat = 236
    private static let barWidth: CGFloat = 16

    private let dim = Color(hex: "5A6B85")

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
            let offset = CGSize(
                width: (size.width - Self.designSize.width * scale) / 2,
                height: (size.height - Self.designSize.height * scale) / 2
            )
            context.translateBy(x: offset.width, y: offset.height)
            context.scaleBy(x: scale, y: scale)

            let top = Self.figureTop, bottom = Self.figureBottom
            let levelY = bottom - CGFloat(fraction) * (bottom - top)
            let hasScore = score != nil

            // Body outline and dim nerves
            let outline = BodyPaths.outline()
            let nerves = BodyPaths.nerves()
            context.stroke(outline, with: .color(dim.opacity(0.9)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            context.stroke(BodyPaths.head(), with: .color(dim.opacity(0.9)), lineWidth: 2.2)
            context.stroke(nerves, with: .color(dim.opacity(0.55)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            // Lit nerves below the level line, with a soft glow
            if hasScore && fraction > 0 {
                var lit = context
                lit.clip(to: Path(CGRect(x: 0, y: levelY, width: 210, height: bottom - levelY + 10)))
                lit.addFilter(.shadow(color: color.opacity(0.9), radius: 6))
                lit.stroke(nerves, with: .color(color), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            }

            // Brain lights up only when the level reaches the head
            let brainLit = hasScore && levelY <= 52
            let brain = context.resolve(Image(systemName: "brain"))
            var brainContext = context
            if brainLit { brainContext.addFilter(.shadow(color: color.opacity(0.9), radius: 6)) }
            brainContext.opacity = brainLit ? 1 : 0.75
            var tinted = brain
            tinted.shading = .color(brainLit ? color : dim)
            brainContext.draw(tinted, in: CGRect(x: 84, y: 22, width: 32, height: 28))

            // Level bar
            let barRect = CGRect(x: Self.barX, y: top, width: Self.barWidth, height: bottom - top)
            let barShape = Path(roundedRect: barRect, cornerRadius: Self.barWidth / 2)
            context.stroke(barShape, with: .color(dim.opacity(0.9)), lineWidth: 2)
            if hasScore && fraction > 0 {
                var fill = context
                fill.clip(to: barShape)
                fill.fill(Path(CGRect(x: barRect.minX, y: levelY, width: barRect.width, height: bottom - levelY)), with: .color(color))
            }

            // Dashed level line and score label
            if hasScore {
                var line = Path()
                line.move(to: CGPoint(x: 14, y: levelY))
                line.addLine(to: CGPoint(x: Self.barX - 4, y: levelY))
                context.stroke(line, with: .color(color.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            }
            // Counts up with the light level and lands on the score
            let label = Text(hasScore ? "\(Int((fraction * 100).rounded()))" : "--")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundColor(hasScore ? color : dim)
            let labelY = hasScore ? min(max(levelY, top + 18), bottom - 18) : (top + bottom) / 2
            context.draw(label, at: CGPoint(x: Self.barX + Self.barWidth + 10, y: labelY), anchor: .leading)
        }
    }
}

// MARK: - Paths

/// Hand-drawn body in a 200 × 400 design space, built from the right half and mirrored.
private enum BodyPaths {

    static func head() -> Path {
        Path(ellipseIn: CGRect(x: 76, y: 12, width: 48, height: 52))
    }

    /// Body silhouette from the left side of the neck, around the body, to the right side.
    static func outline() -> Path {
        let rightHalf: [CGPoint] = [
            p(107, 62), p(109, 74), p(124, 80), p(140, 85), p(149, 96), p(152, 116),
            p(155, 150), p(159, 180), p(164, 210), p(169, 236), p(176, 252), p(178, 266),
            p(170, 276), p(163, 266), p(160, 248), p(153, 216), p(146, 186), p(141, 156),
            p(137, 124), p(135, 150), p(131, 178), p(136, 206), p(136, 240), p(133, 276),
            p(130, 300), p(131, 330), p(126, 362), p(126, 380), p(132, 390), p(110, 392),
            p(108, 376), p(108, 340), p(106, 300), p(105, 262), p(103, 232), p(100, 222)
        ]
        // Left neck → down the left side → crotch → up the right side → right neck.
        // The crotch point sits on the center line, so the right half skips it.
        let leftHalf = rightHalf.map(mirror)
        return smoothPath(leftHalf + rightHalf.reversed().dropFirst())
    }

    /// Spinal cord plus mirrored arm, chest and leg nerves.
    static func nerves() -> Path {
        var path = Path()
        // Spinal cord: brain stem to pelvis
        path.addPath(smoothPath([p(100, 50), p(100, 90), p(100, 140), p(100, 190), p(100, 222)]))

        let rightBranches: [[CGPoint]] = [
            // Shoulder into the arm, down to the hand
            [p(100, 80), p(116, 88), p(134, 96), p(144, 112), p(148, 150), p(153, 186), p(160, 220), p(167, 244), p(172, 262)],
            // Forearm branches
            [p(156, 200), p(148, 212)],
            [p(162, 228), p(168, 238)],
            // Chest
            [p(100, 96), p(114, 104), p(122, 118)],
            [p(100, 128), p(116, 136)],
            [p(100, 160), p(114, 168)],
            // Pelvis into the leg (sciatic), down to the foot
            [p(100, 196), p(110, 208), p(117, 232), p(119, 270), p(119, 310), p(118, 350), p(116, 384)],
            // Hip and leg branches
            [p(110, 208), p(124, 210), p(130, 222)],
            [p(118, 250), p(127, 240)],
            [p(119, 282), p(111, 296)],
            [p(119, 330), p(126, 344)],
            [p(118, 364), p(110, 376)]
        ]
        for branch in rightBranches {
            path.addPath(smoothPath(branch))
            path.addPath(smoothPath(branch.map(mirror)))
        }
        return path
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private static func mirror(_ point: CGPoint) -> CGPoint { CGPoint(x: 200 - point.x, y: point.y) }

    /// Catmull-Rom spline through the points, so hand-placed points read as smooth curves.
    static func smoothPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard points.count > 1 else { return path }
        path.move(to: points[0])
        guard points.count > 2 else {
            path.addLine(to: points[1])
            return path
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

#Preview {
    VStack(spacing: 24) {
        CNSBodyGauge(score: 60, color: .cyan).frame(height: 340)
        HStack {
            CNSBodyGauge(score: 85, color: .recoveryZoneGreen).frame(height: 200)
            CNSBodyGauge(score: 25, color: .recoveryZoneRed).frame(height: 200)
            CNSBodyGauge(score: nil, color: .secondaryText).frame(height: 200)
        }
    }
    .padding()
    .background(Color.appBackground)
}
