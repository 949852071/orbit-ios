import SwiftUI
import UIKit

/// 能拖动选择任意一段文字的文本。SwiftUI 的 Text 在 iOS 上只能整段复制，
/// 这里用只读的 UITextView，长按后可以拖动两端的把手选中一部分再复制。
struct SelectableText: UIViewRepresentable {
    let text: String
    var markdown = false
    var textStyle: UIFont.TextStyle = .body
    var color: UIColor = .label
    var monospaced = false

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.isScrollEnabled = false
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.adjustsFontForContentSizeCategory = true
        v.dataDetectorTypes = [.link]
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        let attributed = makeAttributed()
        if v.attributedText != attributed { v.attributedText = attributed }
        v.tintColor = color == .white ? .white : UIColor(Theme.accent)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width - 60
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: min(width, ceil(fit.width)), height: ceil(fit.height))
    }

    private var baseFont: UIFont {
        let f = UIFont.preferredFont(forTextStyle: textStyle)
        return monospaced ? UIFont.monospacedSystemFont(ofSize: f.pointSize * 0.92, weight: .regular) : f
    }

    private func makeAttributed() -> NSAttributedString {
        let base = baseFont
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        let baseAttrs: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color, .paragraphStyle: para]
        guard markdown,
              let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else {
            return NSAttributedString(string: text, attributes: baseAttrs)
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var attrs = baseAttrs
            var font = base
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    font = UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular)
                    attrs[.backgroundColor] = color.withAlphaComponent(0.10)
                }
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if !traits.isEmpty, let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)) {
                    font = UIFont(descriptor: d, size: font.pointSize)
                }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let link = run.link { attrs[.link] = link }
            attrs[.font] = font
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }
}

extension Prefs {
    /// 和 chatFont 对应的 UIKit 字号。
    static func chatTextStyle(_ name: String) -> UIFont.TextStyle {
        switch name {
        case "small": return .subheadline
        case "large": return .title3
        default: return .body
        }
    }
}
