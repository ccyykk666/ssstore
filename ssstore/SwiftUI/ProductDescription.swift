import CoreText
import SwiftUI
import UIKit

struct ProductDescription: View {
    private static let limit = 6
    private static let toggleURL = URL(string: "ssstore://description")!
    private static let ellipsis = "\u{2060}…\u{00a0}"
    private static let more = "更\u{2060}多"
    let text: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0
    @State private var expanded = false

    // Keep the ellipsis and the link together, reserving their actual width on the last line.
    private static func preview(_ text: String, width: CGFloat, font: UIFont) -> String? {
        guard width > 0 else { return nil }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let source = NSAttributedString(string: text, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(source)
        var start = 0
        for line in 1...limit {
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            guard count > 0, start + count < source.length else { return nil }
            if line == limit {
                let reserved = ceil(((ellipsis + more) as NSString).size(withAttributes: attributes).width)
                let available = max(0, width - reserved)
                let fit = available > 0 ? CTTypesetterSuggestClusterBreak(typesetter, start, Double(available)) : 0
                var end = start + min(fit, count)
                // Core Text reports UTF-16 offsets. Only cut at a complete Swift character.
                while end > 0 {
                    if let range = Range(NSRange(location: 0, length: end), in: text) {
                        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    end -= 1
                }
                return ""
            }
            start += count
        }
        return nil
    }

    static func display(_ text: String, width: CGFloat, font: UIFont, expanded: Bool) -> AttributedString {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let preview = Self.preview(source, width: width, font: font) else { return AttributedString(source) }
        var result = AttributedString(expanded ? source + "\u{00a0}" : preview + Self.ellipsis)
        var action = AttributedString(expanded ? "收\u{2060}起" : Self.more)
        action.link = Self.toggleURL
        result.append(action)
        return result
    }

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        Text(Self.display(text, width: width, font: font, expanded: expanded))
            .font(Font(font))
            .tint(.blue)
            .lineLimit(width > 0 ? nil : Self.limit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .environment(\.openURL, OpenURLAction { url in
                guard url == Self.toggleURL else { return .discarded }
                withAnimation { expanded.toggle() }
                return .handled
            })
    }
}
