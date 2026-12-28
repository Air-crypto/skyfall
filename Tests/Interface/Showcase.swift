import AppKit
import SkyfallL10n
import SkyfallSession
import SwiftUI

// An abstract desktop for the preview. No pixels are read from the display.
struct Sky: View {
    let night: Bool
    var body: some View {
        Canvas { ctx, box in
            let w = box.width
            let h = box.height
            func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            func c(_ rgb: Int) -> Color {
                Color(
                    red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                    blue: Double(rgb & 255) / 255)
            }
            let base = Path(CGRect(origin: .zero, size: box))
            let top = night ? [0x101b3b, 0x364572, 0x9a6a91, 0xe19483] : [0x419aca, 0xa8cfee, 0xf5e4cc, 0xffc19d]
            ctx.fill(
                base,
                with: .linearGradient(
                    Gradient(colors: top.map(c)), startPoint: q(0.58, -0.06), endPoint: q(0.3, 0.97)))
            for i in 0..<4 {
                let plates =
                    night
                    ? [
                        [0x7f7ad6, 0x303183, 0x130f3e], [0x019dc4, 0x184d9c, 0x101941],
                        [0x3233ac, 0x273387, 0x141634], [0x405ea3, 0x20245b, 0x0f122d],
                    ]
                    : [
                        [0x36c6ed, 0x487ddd, 0x676ad7], [0x62e7f3, 0x1679d5, 0x1853b6],
                        [0xc7c1ff, 0x667ce1, 0x214ba9], [0xa9f4ef, 0x1b9edf, 0x055cbf],
                    ]
                var p = Path()
                switch i {
                case 0:
                    p.move(to: q(-0.1, 0.74))
                    p.addCurve(to: q(1.1, 0.47), control1: q(0.28, 0.64), control2: q(0.46, 1.12))
                case 1:
                    p.move(to: q(-0.1, 0.65))
                    p.addCurve(to: q(1.1, 0.39), control1: q(0.18, 1.02), control2: q(0.87, 0.83))
                case 2:
                    p.move(to: q(-0.1, 0.59))
                    p.addCurve(to: q(1.1, 0.78), control1: q(0.34, 0.69), control2: q(0.64, 1.18))
                default:
                    p.move(to: q(-0.1, 1.15))
                    p.addCurve(to: q(1.1, 0.32), control1: q(0.16, 0.76), control2: q(0.87, 1.02))
                }
                p.addLine(to: q(1.1, 1.2))
                p.addLine(to: q(-0.1, 1.2))
                p.closeSubpath()
                let colors = plates[i].map(c)
                ctx.drawLayer { sub in
                    sub.addFilter(.blur(radius: i == 1 ? 4 : 1.25))
                    sub.fill(
                        p,
                        with: .linearGradient(
                            Gradient(colors: colors), startPoint: q(0.78, 0.62), endPoint: q(0.55, 1.02)))
                    sub.stroke(p, with: .color(.white.opacity(night ? 0.28 : 0.65)), lineWidth: 1.5)
                }
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                Rectangle().fill(.black.opacity(night ? 0.08 : 0.055)).frame(height: 30)
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                    .fill(Color(red: 0.027, green: 0.035, blue: 0.061)).frame(width: 148, height: 29)
            }
        }
    }
}

struct DemoOverlay: View {
    let sample: Example
    let night: Bool
    var time: Double = 0
    var level: Double = 0.6
    var opacity: Double = 1
    var reply: Double = 1
    var body: some View {
        let card = sample.card
        let p = sample.presentation(card)
        let actions = FloatingCallbacks()
        VStack(spacing: -p.tuck) {
            if p.typing {
                FloatingComposer(model: p, callbacks: actions, draft: FloatingDraft(), width: 282, sample: "")
                    .compositingGroup().shadow(color: .black.opacity(0.23), radius: 6, y: 2)
            } else {
                GlassOrb(state: p.phase, level: sample == .listening ? level : 0, sampleTime: time)
                    .compositingGroup().shadow(color: .black.opacity(0.11), radius: 4, y: 2).zIndex(1)
            }
            if p.hasMessage {
                FloatingMessage(model: p, card: card, callbacks: actions)
                    .compositingGroup().shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    .opacity(opacity)
                if !p.caption.isEmpty {
                    FloatingAnswer(text: p.caption, widthLimit: 370)
                        .compositingGroup().shadow(color: .black.opacity(0.13), radius: 4, y: 2)
                        .padding(.top, FloatingGeometry.answerGap + p.tuck)
                        .opacity(reply)
                }
            }
        }
        .environment(\.colorScheme, night ? .dark : .light)
        .environment(\.skyfallSnapshotSurface, true)
        .skyfallLocalization(.english)
    }
}
struct Display: View {
    var sample: Example
    var night = false
    var seconds: Double = 0
    var level: Double = 0.8
    var opacity: Double = 1
    var reply: Double = 1
    var body: some View {
        Sky(night: night)
            .overlay(alignment: .top) {
                DemoOverlay(
                    sample: sample, night: night, time: seconds, level: level, opacity: opacity, reply: reply
                )
                .padding(.top, 36)
            }
            .clipped()
    }
}
struct Poster: View {
    func tile(_ label: String, _ sample: Example, _ dark: Bool, _ width: CGFloat, _ height: CGFloat) -> some View {
        VStack(spacing: 9) {
            Display(sample: sample, night: dark, seconds: sample == .working ? 2.1 : 0.0)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(
                        .black.opacity(0.07), lineWidth: 0.7))
            Text(verbatim: label).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.28))
        }
    }
    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 12) {
                tile("Idle", .quiet, false, 244, 168)
                tile("Listening", .listening, false, 244, 168)
                tile("Working", .working, true, 244, 168)
            }
            HStack(spacing: 12) {
                tile("Typing", .typing, true, 372, 234)
                tile("Reply", .shortReply, false, 372, 234)
            }
        }
        .padding(18).background(Color(white: 0.975))
        .environment(\.colorScheme, .light)
    }
}

@MainActor enum PreviewMotion {
    static func clip() throws {
        let directory = URL(fileURLWithPath: "frames", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for i in 0..<240 {
            try autoreleasepool {
                let t = Double(i) / 24
                let sample: Example =
                    t < 1.0
                    ? .quiet : (t < 3.8 ? .listening : (t < 6.1 ? .working : (t < 9.1 ? .shortReply : .quiet)))
                func ease(_ v: Double) -> Double {
                    let a = min(1, max(v, 0))
                    return a * a * (3 - 2 * a)
                }
                let level = (0.45 + 0.26 * sin(t * 14) + 0.22 * sin(t * 7.3)) * ease((t - 1) * 5)
                let stamp: Double = sample == .listening ? t - 1 : (sample == .working ? t - 3.8 : 0)
                let background = Display(
                    sample: sample, night: false, seconds: stamp, level: level,
                    opacity: ease((t - 1) * 7), reply: ease((t - 6.1) * 6.25)
                )
                .frame(width: 520, height: 300)
                let renderer = ImageRenderer(content: background)
                renderer.scale = 2
                guard let cg = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!
                try png.write(to: directory.appendingPathComponent(String(format: "%04d.png", i)))
            }
        }
        print("Motion frames rendered")
    }
}
// A static guide using the same presentation views as the app, with a
// Illustration of the two menus. All screen content is synthetic.
struct PowerPoster: View {
    private let ink = Color(red: 0.09, green: 0.13, blue: 0.19)
    private var hairline: some View {
        RoundedRectangle(cornerRadius: 16).strokeBorder(ink.opacity(0.09), lineWidth: 0.8)
    }
    private func menuRow(_ title: String, _ symbol: String?, _ trailing: String = "") -> some View {
        HStack(spacing: 8) {
            Group {
                if let symbol { Image(systemName: symbol) }
                else { Color.clear }
            }.frame(width: 16, height: 15)
            Text(verbatim: title)
            Spacer()
            if trailing == ">" {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
            } else {
                Text(verbatim: trailing).opacity(0.65)
            }
        }
        .font(.system(size: 14))
        .frame(height: 24)
    }
    private func menu(_ live: Bool) -> some View {
        let icon = live ? "waveform.circle.fill" : "pause.circle"
        let rule = Rectangle().fill(live ? Color.white.opacity(0.2) : ink.opacity(0.14))
            .frame(height: 0.7).padding(.vertical, 6)
        return ZStack(alignment: .topTrailing) {
            Sky(night: live)
            HStack(spacing: 13) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 30, height: 24)
                    .background(.white.opacity(0.27), in: RoundedRectangle(cornerRadius: 6))
                Image(systemName: "wifi").font(.system(size: 14, weight: .semibold))
                Image(systemName: "battery.100percent").font(.system(size: 18))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.32), radius: 1, y: 0.5)
            .padding(.top, 3).padding(.trailing, 16)
            VStack(alignment: .leading, spacing: 0) {
                Label(live ? "Stop Skyfall" : "Start Skyfall", systemImage: live ? "stop.fill" : "play.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(live ? Color.white : ink)
                    .padding(.top, 13)
                Text(live ? "Listening · Pauses in 4:32" : "Paused · Microphone off")
                    .font(.system(size: 13)).padding(.top, 6)
                    .foregroundStyle(live ? Color.white.opacity(0.78) : ink.opacity(0.68))
                    .padding(.bottom, 5)
                if live {
                    menuRow("Type a request…", "keyboard")
                    menuRow("Mute microphone", "mic.slash")
                    menuRow("Voice profile…", "person.wave.2")
                }
                rule
                menuRow("History & drafts", "clock.arrow.circlepath", ">")
                menuRow("Settings…", "gearshape", "⌘,")
                menuRow("More", "ellipsis.circle", ">")
                rule
                menuRow("Quit", nil, "⌘Q").padding(.bottom, 7)
            }
            .foregroundStyle(live ? Color.white : ink)
            .frame(width: 208, alignment: .leading)
            .padding(.horizontal, 16)
            .background(
                live
                    ? Color(red: 0.08, green: 0.11, blue: 0.19).opacity(0.94)
                    : Color(red: 0.956, green: 0.973, blue: 1).opacity(0.96), in: RoundedRectangle(cornerRadius: 18)
            )
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.3), lineWidth: 0.9))
            .shadow(color: ink.opacity(0.24), radius: 9, y: 4)
            .padding(.trailing, 18).padding(.top, 34)
        }
        .frame(width: 411, height: 316)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(hairline)
    }
    private func note(_ title: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
            Text(verbatim: line).font(.system(size: 13)).foregroundStyle(ink.opacity(0.79))
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 3)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 12) {
                GlassOrb(state: .quiet, sampleTime: 0).frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skyfall").font(.system(size: 25, weight: .semibold)).foregroundStyle(ink)
                    Text("Start and stop from the menu bar").font(.system(size: 15)).foregroundStyle(
                        ink.opacity(0.76))
                }
                Spacer()
                Text("ON DEVICE").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1.2)
                    .foregroundStyle(ink.opacity(0.65)).padding(.trailing, 4)
            }
            HStack(spacing: 18) {
                VStack(spacing: 11) {
                    menu(false)
                    note("Paused on launch", "The mic is off and the models are unloaded.")
                }
                VStack(spacing: 11) {
                    menu(true)
                    note("Hands-free while active", "A verified voice request restarts the countdown.")
                }
            }
            HStack(spacing: 18) {
                ForEach([Example.working, .shortReply], id: \.self) { sample in
                    VStack(spacing: 11) {
                        Display(sample: sample, night: sample == .working, seconds: 2.1)
                            .frame(width: 411, height: 212)
                            .clipShape(RoundedRectangle(cornerRadius: 16)).overlay(hairline)
                        if sample == .working {
                            note("During a task", "Click the square to cancel just this request.")
                        } else {
                            note("After a reply", "The overlay tucks away between requests.")
                        }
                    }
                }
            }
        }
        .frame(width: 840).padding(25)
        .background(Color(red: 0.976, green: 0.978, blue: 0.987))
        .environment(\.colorScheme, .light)
    }
}
