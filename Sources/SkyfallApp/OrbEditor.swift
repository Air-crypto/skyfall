import AppKit

/// A local plain-text editor. Width and height are the only draft data passed
/// to SwiftUI. Using the same editor for a one-line and a wrapped request keeps
/// the selection and any marked input intact when the pill expands.
@MainActor final class OrbEditor: NSTextView {
    unowned let clip: NSScrollView
    private let backing = NSTextStorage()
    var placeholder = "Control computer"
    var changed: ((String) -> Void)?
    var submitted: ((String) -> Void)?
    var dismissed: (() -> Void)?
    private let textFont = NSFont.systemFont(ofSize: 15)

    init(clip: NSScrollView) {
        self.clip = clip
        let container = NSTextContainer(size: CGSize(width: 186, height: CGFloat.greatestFiniteMagnitude))
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        backing.addLayoutManager(layout)
        super.init(frame: CGRect(x: 0, y: 0, width: 186, height: 21), textContainer: container)
        clip.frame = frame
        clip.drawsBackground = false
        clip.borderType = .noBorder
        clip.hasVerticalScroller = false
        clip.hasHorizontalScroller = false
        clip.automaticallyAdjustsContentInsets = false
        clip.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        clip.verticalScrollElasticity = .none
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        usesFindBar = false
        isFieldEditor = false
        isEditable = true
        isSelectable = true
        allowsUndo = true
        usesFontPanel = false
        isGrammarCheckingEnabled = false
        isContinuousSpellCheckingEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        if #available(macOS 15.0, *) { writingToolsBehavior = .none }
        isHorizontallyResizable = false
        isVerticallyResizable = true
        minSize = CGSize(width: 0, height: 20)
        maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        autoresizingMask = [.width]
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.containerSize = CGSize(width: 186, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = true
        font = textFont
        textColor = .labelColor
        insertionPointColor = .controlAccentColor
        clip.documentView = self
    }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() {
            (placeholder as NSString).draw(
                at: NSPoint(x: 0, y: 0),
                withAttributes: [.font: textFont, .foregroundColor: NSColor.secondaryLabelColor])
        }
    }
    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        changed?(string)
    }
    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { super.insertNewline(sender) } else { submitted?(string) }
    }
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { dismissed?() }
    }
    func clearText() {
        string = ""
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }
    func fit() {
        let w = max(1, clip.contentSize.width)
        let h = max(1, clip.contentSize.height)
        if abs(bounds.width - w) > 0.25 { setFrameSize(NSSize(width: w, height: max(h, frame.height))) }
        if let textContainer, let layoutManager {
            layoutManager.ensureLayout(for: textContainer)
            let used = max(
                layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
            setFrameSize(NSSize(width: w, height: max(h, ceil(used))))
        }
        scrollRangeToVisible(selectedRange())
    }
}
