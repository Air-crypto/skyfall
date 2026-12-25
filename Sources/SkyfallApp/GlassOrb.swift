import AppKit
import SwiftUI

/// The same silhouette marks the control and the point Skyfall is acting on.
/// The point at (1, 1) is the cursor's hot spot.
struct SoftPointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0.6, y: 5.6))
        p.addCurve(
            to: CGPoint(x: 5.6, y: 0.6), control1: CGPoint(x: -0.65, y: 1.1), control2: CGPoint(x: 1.1, y: -0.65))
        p.addLine(to: CGPoint(x: 16.9, y: 4.5))
        p.addCurve(
            to: CGPoint(x: 16.5, y: 12.1), control1: CGPoint(x: 21.3, y: 6.1), control2: CGPoint(x: 21.1, y: 11.1))
        p.addCurve(
            to: CGPoint(x: 12.1, y: 16.5), control1: CGPoint(x: 13.1, y: 12.8), control2: CGPoint(x: 12.8, y: 13.1))
        p.addCurve(
            to: CGPoint(x: 4.5, y: 16.9), control1: CGPoint(x: 11.1, y: 21.1), control2: CGPoint(x: 6.1, y: 21.3))
        p.closeSubpath()
        return p.applying(.init(a: rect.width / 20, b: 0, c: 0, d: rect.height / 20, tx: rect.minX, ty: rect.minY))
    }
}

/// Drawn in points. Rounded arcs, with a very short eased join between lobes.
struct CloudEdge: Shape {
    var turn: Double
    var fullness: Double
    var phase: Double

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) * 0.5
        func point(_ i: Int, _ x: Double, _ y: Double) -> CGPoint {
            let a = turn + Double(i) * .pi / 3
            return CGPoint(
                x: rect.midX + r * (x * cos(a) - y * sin(a)),
                y: rect.midY + r * (x * sin(a) + y * cos(a)))
        }
        var p = Path()
        p.move(to: point(0, 0.754, -0.435))
        for i in 0..<6 {
            let rise = 0.975 + fullness * (0.010 + 0.015 * cos(phase + Double(i) * .pi * 2 / 3))
            p.addCurve(to: point(i, rise, 0), control1: point(i, 0.88, -0.385), control2: point(i, rise, -0.202))
            p.addCurve(to: point(i, 0.754, 0.435), control1: point(i, rise, 0.202), control2: point(i, 0.88, 0.385))
        }
        p.closeSubpath()
        return p
    }
}

extension Color {
    fileprivate init(rgb: UInt32) {
        self.init(
            .sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255)
    }
}

enum OrbPhase: String, Equatable {
    case quiet, listening, working, speaking, waiting, muted, finished, problem
    var moving: Bool { self == .working || self == .listening || self == .speaking }
}

/// No view hierarchy, timer or microphone is created per lobe. The clock only
/// runs during speech / a running task. In quiet rooms the resting orb is still.
struct GlassOrb: View {
    static let side: CGFloat = 64
    var state: OrbPhase
    var level: Double = 0
    var sampleTime: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let animate = state.moving && !reduceMotion && sampleTime == nil
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !animate)) { clock in
            let time = sampleTime ?? (animate ? clock.date.timeIntervalSinceReferenceDate : 0)
            face(time: time)
        }
        .frame(width: Self.side, height: Self.side)
        .accessibilityHidden(true)
    }

    private func face(time t: Double) -> some View {
        let busy = state == .working
        let muted = state == .muted
        let v = reduceMotion ? 0 : min(1, max(0, level))
        let phase = t * (busy ? 2.35 : 1.4)
        let spin = 0.38 + (busy ? t * 0.54 : 0.145 * sin(phase * 0.8))
        let edge = CloudEdge(turn: spin, fullness: busy ? 1 : v, phase: phase)
        let pale = scheme == .dark
        return ZStack {
            // Diffuse ice at the rim, moving caustics inside. Keeping these in
            // one canvas also keeps the desktop and its colors out of memory.
            Canvas { ctx, size in
                let box = CGRect(origin: .zero, size: size).insetBy(dx: 0.7, dy: 0.7)
                let contour = edge.path(in: box)
                let w = size.width
                func xy(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * w) }
                ctx.clip(to: contour)
                let wash: [Color] = [
                    Color(rgb: 0xa7ebff), Color(rgb: 0x32beef), Color(rgb: 0x3285ee), Color(rgb: 0x8ad9ff),
                ]
                ctx.fill(
                    contour,
                    with: .linearGradient(Gradient(colors: wash), startPoint: xy(0.72, 0), endPoint: xy(0.31, 1)))
                func pool(_ hex: UInt32, _ alpha: Double, _ x: Double, _ y: Double, _ radius: Double) {
                    let tint = Color(rgb: hex)
                    let gr = Gradient(stops: [
                        .init(color: tint.opacity(alpha), location: 0),
                        .init(color: tint.opacity(alpha * 0.7), location: 0.43),
                        .init(color: tint.opacity(0), location: 1),
                    ])
                    ctx.fill(
                        contour, with: .radialGradient(gr, center: xy(x, y), startRadius: 0, endRadius: radius * w))
                }
                pool(0x0bdff8, 0.97, 0.66 + 0.08 * sin(phase), 0.33 + 0.08 * cos(phase), 0.46)
                pool(0x0770d8, 0.76, 0.33 - 0.11 * cos(phase), 0.44, 0.36)
                pool(0x123dce, 0.95, 0.51 + 0.13 * sin(phase * 0.83), 0.76 - 0.07 * v, 0.37)
                pool(0x9aefff, 0.57, 0.34, 0.18 + 0.14 * sin(phase), 0.32)
                pool(0x38eeff, 0.45 * v, 0.77, 0.48, 0.31)
                if pale { pool(0xb4d9ff, 0.39, 0.49, 0.35, 0.83) }
                ctx.drawLayer { c in
                    c.addFilter(.blur(radius: 4.7))
                    c.stroke(
                        contour, with: .color(Color(rgb: 0xe5faff).opacity(pale ? 0.78 : 0.72)), lineWidth: 8.3)
                }
                ctx.drawLayer { c in
                    c.addFilter(.blur(radius: 1.4))
                    c.stroke(contour, with: .color(.white.opacity(0.7)), lineWidth: 2.6)
                }
                ctx.stroke(contour, with: .color(.white.opacity(pale ? 0.55 : 0.42)), lineWidth: 1.2)
            }
            .opacity(solid ? 1 : (pale ? 0.88 : 0.9))
            .saturation(muted ? 0.18 : 1)
            .scaleEffect(0.984 + 0.022 * v + (busy ? 0.016 * sin(phase) : 0))
            if muted {
                Image(systemName: "mic.slash.fill").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(rgb: 0x253954))
            } else {
                SoftPointer()
                    .fill(
                        LinearGradient(
                            colors: [Color(rgb: 0x06456b), Color(rgb: 0x0d276f)],
                            startPoint: .top, endPoint: .bottom)
                    )
                    .opacity(contrast == .increased ? 1 : (pale ? 0.54 : 0.78))
                    .frame(width: 20, height: 20)
                    .offset(x: 0.7, y: 0.7)
            }
        }
    }
}

/// The background samples only the compositor's material, never a screenshot.
private struct FloatingMaterial: NSViewRepresentable {
    let radius: CGFloat
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerCurve = .circular
        view.layer?.cornerRadius = radius
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.layer?.cornerRadius = radius
    }
}

struct FloatingSurface: View {
    let radius: CGFloat
    var focus = false
    @Environment(\.skyfallSnapshotSurface) private var snapshot
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let base = Color(rgb: dark ? 0x242428 : 0xf8f9fb)
        ZStack {
            if !snapshot && !solid { FloatingMaterial(radius: radius) }
            shape.fill(base.opacity(solid ? 1 : (snapshot ? (focus ? 0.60 : 0.82) : (dark ? 0.53 : 0.43))))
            shape.strokeBorder(.white.opacity(dark ? 0.14 : 0.63), lineWidth: 0.8)
            if focus {
                shape.strokeBorder(Color(rgb: dark ? 0x219ecc : 0x198ff0), lineWidth: 2.2)
                shape.inset(by: 2.3).strokeBorder(.white.opacity(dark ? 0.07 : 0.32), lineWidth: 0.7)
            } else {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.48 : 0.07), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
