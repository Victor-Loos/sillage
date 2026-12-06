#if os(macOS)
import Foundation

/// Extract text without a web renderer, scripts, images or remote stylesheets.
/// External DTDs and entities are disabled as well.
enum LocalHTMLImport {
    static func plainText(from data: Data) throws -> String {
        let document = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        guard document.rootElement() != nil else { throw CocoaError(.fileReadCorruptFile) }
        let blocks: Set<String> = ["address", "article", "aside", "blockquote", "div", "dl", "dt", "dd", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tr", "ul"]
        let omitted: Set<String> = ["head", "script", "style", "template"]
        var result = ""
        func lineBreak() {
            if !result.isEmpty, !result.hasSuffix("\n") { result += "\n" }
        }
        func visit(_ node: XMLNode, preservingWhitespace: Bool = false) {
            if node.kind == .text {
                let value = node.stringValue ?? ""
                if preservingWhitespace { result += value }
                else {
                    var normalized = value.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
                    if result.isEmpty || result.hasSuffix("\n") { normalized = String(normalized.drop(while: { $0 == " " })) }
                    result += normalized
                }
                return
            }
            guard node.kind == .element || node.kind == .document else { return }
            let tag = (node.localName ?? node.name)?.lowercased() ?? ""
            if omitted.contains(tag) { return }
            if tag == "br" || blocks.contains(tag) { lineBreak() }
            if tag == "img", let alt = (node as? XMLElement)?.attribute(forName: "alt")?.stringValue { result += alt }
            for child in node.children ?? [] { visit(child, preservingWhitespace: preservingWhitespace || tag == "pre") }
            if tag == "td" || tag == "th" { result += "\t" }
            if blocks.contains(tag) { lineBreak() }
        }
        visit(document)
        return result.trimmingCharacters(in: .newlines)
    }
}

#endif
