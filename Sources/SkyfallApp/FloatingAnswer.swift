import SwiftUI

/// A separate caption leaves the stop control at a predictable location.
/// Its window is no bigger than the caption, so the gap above it belongs to
/// the app below. A longer answer can be scrolled independently of the HUD.
struct FloatingAnswer: View {
    let text: String
    let widthLimit: CGFloat
    var scrollHeight: CGFloat? = nil
    var close: () -> Void = {}
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var caption: some View {
        Text(verbatim: text)
            .font(.system(size: 20.5, weight: .regular))
            .foregroundStyle(.white)
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var content: some View {
        let limit = max(60, widthLimit - 32)
        return Group {
            if let scrollHeight {
                ScrollView(.vertical) {
                    caption.frame(width: limit, alignment: .leading)
                }
                .frame(width: limit, height: scrollHeight)
            } else {
                // Propose the real width to Text before measuring the height.
                // A fixed-width outer frame alone reports the one-line ideal
                // size even when the compositor wraps the last words.
                let size = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 20.5)])
                caption.frame(width: min(limit, ceil(size.width) + 2), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    var body: some View {
        content.padding(.vertical, 11)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 23, style: .circular).fill(Color.black.opacity(solid ? 1 : 0.97))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 23, style: .circular).strokeBorder(
                    .white.opacity(0.10), lineWidth: 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 23))
            .onTapGesture(perform: close)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityHint("Dismiss answer")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { close() }
            .help("Dismiss answer")
    }
}
