import SwiftUI
import VoltDashCore

/// Minimalist Tesla-inspired 3D perspective road & ego-vehicle telemetry stage.
/// Renders lane rails (Precision Blue on Autopilot), steering curve response,
/// synchronized turn-signal corner indicators, brake tail-bar, door ajar indicators,
/// and side blind-spot caution/critical arcs.
public struct RoadVisualizationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let snapshot: TelemetrySnapshot
    let blinkerOn: Bool
    let palette: VoltPalette

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || snapshot.speedKph < 1)) { timeline in
            let dashPhase = reduceMotion ? 0 : (timeline.date.timeIntervalSinceReferenceDate * max(0.8, snapshot.speedKph / 24.0))
                .truncatingRemainder(dividingBy: 1.0)

            Canvas { context, size in
                drawRoadStage(context: &context, size: size, dashPhase: dashPhase)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private func drawRoadStage(context: inout GraphicsContext, size: CGSize, dashPhase: Double) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5
        let curveShift = CGFloat(max(-1.0, min(1.0, snapshot.assist.steeringAngleDeg / 65.0))) * w * 0.14

        let horizonY = h * 0.12
        let bottomY = h * 0.96
        let topHalfLane = w * 0.12
        let bottomHalfLane = w * 0.34

        let isAP = snapshot.assist.autopilotState.isEngaged
        let laneColor = isAP ? palette.precisionBlue : palette.inkMuted.opacity(0.65)
        let leftWarn = snapshot.assist.laneDepartureWarning == .left
        let rightWarn = snapshot.assist.laneDepartureWarning == .right

        // Subtle atmospheric horizon fade line (quiet studio discipline)
        let horizonPath = Path { p in
            p.move(to: CGPoint(x: w * 0.14, y: horizonY))
            p.addLine(to: CGPoint(x: w * 0.86, y: horizonY))
        }
        context.stroke(horizonPath, with: .color(palette.hairline), lineWidth: 1)

        // Left & Right primary lane boundaries with steering curvature
        var leftLane = Path()
        leftLane.move(to: CGPoint(x: cx - bottomHalfLane, y: bottomY))
        leftLane.addQuadCurve(
            to: CGPoint(x: cx - topHalfLane + curveShift, y: horizonY),
            control: CGPoint(x: cx - bottomHalfLane * 0.55 + curveShift * 0.35, y: h * 0.52)
        )

        var rightLane = Path()
        rightLane.move(to: CGPoint(x: cx + bottomHalfLane, y: bottomY))
        rightLane.addQuadCurve(
            to: CGPoint(x: cx + topHalfLane + curveShift, y: horizonY),
            control: CGPoint(x: cx + bottomHalfLane * 0.55 + curveShift * 0.35, y: h * 0.52)
        )

        // Autopilot subtle lane corridor fill (restrained opacity, zero neon glow)
        if isAP {
            var corridor = leftLane
            corridor.addLine(to: CGPoint(x: cx + topHalfLane + curveShift, y: horizonY))
            corridor.addQuadCurve(
                to: CGPoint(x: cx + bottomHalfLane, y: bottomY),
                control: CGPoint(x: cx + bottomHalfLane * 0.55 + curveShift * 0.35, y: h * 0.52)
            )
            corridor.closeSubpath()
            context.fill(
                corridor,
                with: .linearGradient(
                    Gradient(colors: [palette.precisionBlue.opacity(0.02), palette.precisionBlue.opacity(0.14)]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                )
            )
        }

        context.stroke(
            leftLane,
            with: .color(leftWarn ? palette.safetyRed : laneColor),
            style: StrokeStyle(lineWidth: isAP || leftWarn ? 2.8 : 1.8, lineCap: .round)
        )
        context.stroke(
            rightLane,
            with: .color(rightWarn ? palette.safetyRed : laneColor),
            style: StrokeStyle(lineWidth: isAP || rightWarn ? 2.8 : 1.8, lineCap: .round)
        )

        // Subtle moving center guide ticks when in motion
        if snapshot.speedKph > 2 {
            for i in 0..<4 {
                let rawT = (Double(i) / 4.0 + dashPhase).truncatingRemainder(dividingBy: 1.0)
                let t = CGFloat(rawT * rawT) // Perspective acceleration
                let y0 = horizonY + (bottomY - horizonY) * t
                let y1 = min(bottomY, y0 + 8 + t * 18)
                let x = cx + curveShift * (1 - t)
                var dash = Path()
                dash.move(to: CGPoint(x: x, y: y0))
                dash.addLine(to: CGPoint(x: x, y: y1))
                context.stroke(
                    dash,
                    with: .color(palette.inkMuted.opacity(Double(t) * 0.35)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
            }
        }

        // Blind-Spot Warning Arcs (Left / Right)
        drawBlindSpotArc(
            context: &context,
            level: snapshot.assist.blindSpotLeft,
            center: CGPoint(x: cx - w * 0.24, y: h * 0.66),
            isLeft: true,
            radius: min(w, h) * 0.19
        )
        drawBlindSpotArc(
            context: &context,
            level: snapshot.assist.blindSpotRight,
            center: CGPoint(x: cx + w * 0.24, y: h * 0.66),
            isLeft: false,
            radius: min(w, h) * 0.19
        )

        // Ego Tesla Minimalist Top-Down Silhouette
        let carW = min(w * 0.24, 72.0)
        let carH = carW * 2.08
        let carRect = CGRect(x: cx - carW * 0.5, y: h * 0.44, width: carW, height: carH)

        // Outer chassis silhouette
        let bodyPath = RoundedRectangle(cornerRadius: carW * 0.34, style: .continuous).path(in: carRect)
        context.fill(bodyPath, with: .color(palette.colorScheme == .dark ? Color(hex: 0x2C2C30) : Color(hex: 0xD8DCE3)))
        context.stroke(bodyPath, with: .color(palette.inkPrimary.opacity(0.32)), lineWidth: 1.2)

        // Panoramic glass canopy
        let glassRect = CGRect(
            x: carRect.minX + carW * 0.16,
            y: carRect.minY + carH * 0.22,
            width: carW * 0.68,
            height: carH * 0.56
        )
        let glassPath = RoundedRectangle(cornerRadius: carW * 0.22, style: .continuous).path(in: glassRect)
        context.fill(glassPath, with: .color(palette.canvas.opacity(0.75)))

        // Low/High Beam subtle forward light cones
        if snapshot.assist.lowBeamOn || snapshot.assist.highBeamOn {
            let beamColor = snapshot.assist.highBeamOn ? palette.precisionBlue.opacity(0.18) : palette.inkPrimary.opacity(0.09)
            let beamLen = snapshot.assist.highBeamOn ? carH * 0.72 : carH * 0.45
            var cone = Path()
            cone.move(to: CGPoint(x: carRect.minX + carW * 0.18, y: carRect.minY + 4))
            cone.addLine(to: CGPoint(x: carRect.minX - carW * 0.26, y: carRect.minY - beamLen))
            cone.addLine(to: CGPoint(x: carRect.maxX + carW * 0.26, y: carRect.minY - beamLen))
            cone.addLine(to: CGPoint(x: carRect.maxX - carW * 0.18, y: carRect.minY + 4))
            cone.closeSubpath()
            context.fill(
                cone,
                with: .linearGradient(
                    Gradient(colors: [beamColor, .clear]),
                    startPoint: CGPoint(x: cx, y: carRect.minY),
                    endPoint: CGPoint(x: cx, y: carRect.minY - beamLen)
                )
            )
        }

        // Brake / Strong Regen Tail-Light Bar
        let brakeLit = snapshot.assist.brakePedalPressed || snapshot.powerKw < -18
        if brakeLit {
            let tailRect = CGRect(x: carRect.minX + carW * 0.14, y: carRect.maxY - 5, width: carW * 0.72, height: 3.5)
            context.fill(Path(roundedRect: tailRect, cornerRadius: 2), with: .color(palette.safetyRed))
        }

        // Synchronized Corner Turn-Signal Pulses on Vehicle Body
        let showLeft = snapshot.turnSignals.leftActive && (reduceMotion || blinkerOn)
        let showRight = snapshot.turnSignals.rightActive && (reduceMotion || blinkerOn)

        if showLeft {
            let frontL = CGRect(x: carRect.minX - 2, y: carRect.minY + 8, width: 5, height: 11)
            let rearL = CGRect(x: carRect.minX - 2, y: carRect.maxY - 19, width: 5, height: 11)
            context.fill(Path(roundedRect: frontL, cornerRadius: 2.5), with: .color(palette.signalGreen))
            context.fill(Path(roundedRect: rearL, cornerRadius: 2.5), with: .color(palette.signalGreen))
        }
        if showRight {
            let frontR = CGRect(x: carRect.maxX - 3, y: carRect.minY + 8, width: 5, height: 11)
            let rearR = CGRect(x: carRect.maxX - 3, y: carRect.maxY - 19, width: 5, height: 11)
            context.fill(Path(roundedRect: frontR, cornerRadius: 2.5), with: .color(palette.signalGreen))
            context.fill(Path(roundedRect: rearR, cornerRadius: 2.5), with: .color(palette.signalGreen))
        }

        // Open Door / Trunk visual ticks
        if snapshot.closures.frontLeftDoorOpen {
            drawDoorWing(context: &context, origin: CGPoint(x: carRect.minX, y: carRect.minY + carH * 0.34), isLeft: true)
        }
        if snapshot.closures.frontRightDoorOpen {
            drawDoorWing(context: &context, origin: CGPoint(x: carRect.maxX, y: carRect.minY + carH * 0.34), isLeft: false)
        }
        if snapshot.closures.rearLeftDoorOpen {
            drawDoorWing(context: &context, origin: CGPoint(x: carRect.minX, y: carRect.minY + carH * 0.60), isLeft: true)
        }
        if snapshot.closures.rearRightDoorOpen {
            drawDoorWing(context: &context, origin: CGPoint(x: carRect.maxX, y: carRect.minY + carH * 0.60), isLeft: false)
        }
    }

    private func drawBlindSpotArc(context: inout GraphicsContext, level: BlindSpotLevel, center: CGPoint, isLeft: Bool, radius: CGFloat) {
        guard level != .none else { return }
        let color = level == .critical ? palette.safetyRed : palette.kineticAmber
        let startDeg: Double = isLeft ? 142 : -38
        let endDeg: Double = isLeft ? 218 : 38

        for ring in 0..<2 {
            let r = radius * (ring == 0 ? 0.78 : 1.0)
            var arc = Path()
            arc.addArc(center: center, radius: r, startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), clockwise: false)
            context.stroke(
                arc,
                with: .color(color.opacity(ring == 0 ? 0.92 : 0.42)),
                style: StrokeStyle(lineWidth: ring == 0 ? 4.5 : 2.5, lineCap: .round)
            )
        }
    }

    private func drawDoorWing(context: inout GraphicsContext, origin: CGPoint, isLeft: Bool) {
        var wing = Path()
        wing.move(to: origin)
        wing.addLine(to: CGPoint(x: origin.x + (isLeft ? -16 : 16), y: origin.y + 12))
        context.stroke(wing, with: .color(palette.safetyRed), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
    }

    private var accessibilitySummary: String {
        var parts: [String] = []
        if snapshot.assist.autopilotState.isEngaged { parts.append("辅助驾驶已激活") }
        if snapshot.assist.blindSpotLeft != .none { parts.append("左侧盲区有车") }
        if snapshot.assist.blindSpotRight != .none { parts.append("右侧盲区有车") }
        return parts.isEmpty ? "车道状态正常" : parts.joined(separator: "，")
    }
}
