import Foundation

/// Render GitHub notes as inert lines, with no external images or actionable links.
public enum ReleaseSummary {
    public static func lines(_ markdown: String) -> [(heading: Bool, text: String)] {
        var lines: [(Bool, String)] = []
        for raw in markdown.prefix(16_000).split(whereSeparator: \.isNewline) {
            var text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let heading = text.hasPrefix("#")
            if heading {
                text = String(text.drop(while: { $0 == "#" || $0 == " " }))
                // The project's standard installation appendix is already covered by the installer UI.
                if text.hasPrefix("安装 · macOS") || text == "安装与校验" { break }
            }
            if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "• " + text.dropFirst(2) }
            if let inline = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                text = String(inline.characters)
            }
            if !text.isEmpty { lines.append((heading, text)) }
        }
        if lines.isEmpty { return [(false, "本次发布未附更新说明，可在 GitHub 发布页查看详情。") ] }
        return lines
    }
}
