import Foundation

/// Portable, allowlisted attributes. Absent values use the editor's defaults.
public struct DocumentTextStyle: Codable, Sendable, Hashable {
    public var bold: Bool?
    public var italic: Bool?
    public var underline: Bool?
    public var strikethrough: Bool?
    public var fontFamily: String?
    public var fontSize: Double?
    public var foregroundColor: String?

    public init(bold: Bool? = nil, italic: Bool? = nil, underline: Bool? = nil,
                strikethrough: Bool? = nil, fontFamily: String? = nil,
                fontSize: Double? = nil, foregroundColor: String? = nil) {
        self.bold = bold; self.italic = italic; self.underline = underline
        self.strikethrough = strikethrough; self.fontFamily = fontFamily
        self.fontSize = fontSize; self.foregroundColor = foregroundColor
    }
}

public struct DocumentStyleSpan: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int
    public var style: DocumentTextStyle
    public init(start: Int, length: Int, style: DocumentTextStyle) {
        self.start = start; self.length = length; self.style = style
    }
}

public enum DocumentAlignment: String, Codable, Sendable { case left, center, right, justified }
public enum DocumentListKind: String, Codable, Sendable { case bullet, ordered }

public struct DocumentParagraph: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int
    public var alignment: DocumentAlignment?
    public var headingLevel: Int?
    public var listKind: DocumentListKind?
    public var listLevel: Int?
    public init(start: Int, length: Int, alignment: DocumentAlignment? = nil,
                headingLevel: Int? = nil, listKind: DocumentListKind? = nil, listLevel: Int? = nil) {
        self.start = start; self.length = length; self.alignment = alignment
        self.headingLevel = headingLevel; self.listKind = listKind; self.listLevel = listLevel
    }
}

public enum DocumentFormattingError: Error, Sendable, LocalizedError {
    case staleSource, invalidRanges, invalidStyle, tooComplex
    public var errorDescription: String? {
        switch self {
        case .staleSource: return "La mise en forme appartient à une autre version du texte."
        case .invalidRanges: return "Les plages de mise en forme du document sont invalides."
        case .invalidStyle: return "Un style du document dépasse les valeurs prises en charge."
        case .tooComplex: return "Le document contient trop de styles. Exportez un extrait plus court."
        }
    }
}

/// The source is an explicit identity, compared by UTF-16 units, never Swift's
/// canonically equivalent String equality. Decorations and attachments have no representation.
public struct DocumentFormatting: Codable, Sendable, Hashable {
    public var sourceText: String
    public var spans: [DocumentStyleSpan]
    public var paragraphs: [DocumentParagraph]
    public init(sourceText: String, spans: [DocumentStyleSpan] = [], paragraphs: [DocumentParagraph] = []) {
        self.sourceText = sourceText; self.spans = spans; self.paragraphs = paragraphs
    }

    public func matches(_ text: String) -> Bool { sourceText.utf16.elementsEqual(text.utf16) }

    /// This paragraph has no character on which AppKit can store attributes.
    public var finalEmptyParagraph: DocumentParagraph? {
        guard sourceText.isEmpty || sourceText.utf16.last == 10 else { return nil }
        return paragraphs.last.flatMap { $0.start == sourceText.utf16.count && $0.length == 0 ? $0 : nil }
    }

    public static func == (lhs: DocumentFormatting, rhs: DocumentFormatting) -> Bool {
        lhs.matches(rhs.sourceText) && lhs.spans == rhs.spans && lhs.paragraphs == rhs.paragraphs
    }
    public func hash(into hasher: inout Hasher) {
        for unit in sourceText.utf16 { hasher.combine(unit) }
        hasher.combine(spans); hasher.combine(paragraphs)
    }


    public func validated(for text: String) throws -> DocumentFormatting {
        guard matches(text) else { throw DocumentFormattingError.staleSource }
        guard spans.count <= 20_000, paragraphs.count <= 20_000 else { throw DocumentFormattingError.tooComplex }
        try validateContents(in: Array(text.utf16))
        return self
    }

    /// The text identity is checked at the public boundary. Edits of our own
    /// source can reuse their UTF-16 buffer instead of allocating it twice.
    private func validateContents(in units: [UInt16]) throws {
        func valid(_ start: Int, _ length: Int) -> Bool {
            guard start >= 0, length >= 0, start <= units.count, length <= units.count - start else { return false }
            return (start == units.count || !(0xDC00...0xDFFF).contains(units[start])) &&
                (start + length == units.count || !(0xDC00...0xDFFF).contains(units[start + length]))
        }
        var end = 0
        for span in spans {
            guard span.length > 0, valid(span.start, span.length), span.start >= end else { throw DocumentFormattingError.invalidRanges }
            end = span.start + span.length
            if let size = span.style.fontSize, !size.isFinite || !(6...144).contains(size) { throw DocumentFormattingError.invalidStyle }
            if let family = span.style.fontFamily,
               family.isEmpty || family.utf8.count > 200 || family.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                throw DocumentFormattingError.invalidStyle
            }
            if let color = span.style.foregroundColor {
                let bytes = color.utf8
                guard bytes.count == 7, bytes.first == 35,
                      bytes.dropFirst().allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                    throw DocumentFormattingError.invalidStyle
                }
            }
        }
        let lines = Self.lineRanges(in: sourceText)
        var lineIndex = 0
        end = 0
        for paragraph in paragraphs {
            guard valid(paragraph.start, paragraph.length), paragraph.start >= end else { throw DocumentFormattingError.invalidRanges }
            // Both collections are ordered. Advance once through the lines;
            // creating and hashing a String key per paragraph is unnecessary.
            while lineIndex < lines.count, lines[lineIndex].location < paragraph.start { lineIndex += 1 }
            guard lineIndex < lines.count, lines[lineIndex].location == paragraph.start,
                  lines[lineIndex].length == paragraph.length else { throw DocumentFormattingError.invalidRanges }
            lineIndex += 1
            end = paragraph.start + paragraph.length
            if let heading = paragraph.headingLevel, !(1...6).contains(heading) { throw DocumentFormattingError.invalidStyle }
            if let level = paragraph.listLevel, !(0...8).contains(level) { throw DocumentFormattingError.invalidStyle }
        }
    }

    /// Logical LF paragraphs; their terminating LF belongs to the paragraph.
    /// An empty final paragraph preserves a trailing newline exactly.
    public static func lineRanges(in text: String) -> [NSRange] {
        var result: [NSRange] = [], start = 0
        for (index, unit) in text.utf16.enumerated() where unit == 10 {
            result.append(NSRange(location: start, length: index + 1 - start)); start = index + 1
        }
        result.append(NSRange(location: start, length: text.utf16.count - start))
        return result
    }

    public func replacingCharacters(in range: NSRange, with replacement: String) throws -> DocumentFormatting {
        guard spans.count <= 20_000, paragraphs.count <= 20_000 else { throw DocumentFormattingError.tooComplex }
        let units = Array(sourceText.utf16)
        try validateContents(in: units)
        guard range.location >= 0, range.length >= 0, range.location <= units.count,
              range.length <= units.count - range.location,
              [range.location, range.location + range.length].allSatisfy({ $0 == units.count || !(0xDC00...0xDFFF).contains(units[$0]) }) else {
            throw DocumentFormattingError.invalidRanges
        }
        let added = replacement.utf16.count, oldEnd = range.location + range.length, delta = added - range.length
        // Reuse the validated UTF-16 buffer. NSString bridging needlessly
        // converts the whole source and can interpret a scalar-safe edit as
        // a grapheme edit on some Foundation implementations.
        var updatedUnits: [UInt16] = []
        updatedUnits.reserveCapacity(units.count - range.length + added)
        updatedUnits.append(contentsOf: units[..<range.location])
        updatedUnits.append(contentsOf: replacement.utf16)
        updatedUnits.append(contentsOf: units[oldEnd...])
        let text = String(decoding: updatedUnits, as: UTF16.self)
        var mapped: [DocumentStyleSpan] = []
        mapped.reserveCapacity(spans.count + 2)
        let inherited = spans.first { $0.start <= range.location && range.location < $0.start + $0.length }?.style
            ?? (range.length == 0 ? spans.last { $0.start + $0.length == range.location }?.style : nil)
        var inserted = false
        for span in spans {
            let end = span.start + span.length
            if span.start < range.location {
                let length = min(end, range.location) - span.start
                if length > 0 { mapped.append(.init(start: span.start, length: length, style: span.style)) }
            }
            if end > oldEnd {
                if !inserted {
                    if added > 0, let inherited { mapped.append(.init(start: range.location, length: added, style: inherited)) }
                    inserted = true
                }
                let start = max(span.start, oldEnd)
                mapped.append(.init(start: start + delta, length: end - start, style: span.style))
            }
        }
        if !inserted, added > 0, let inherited { mapped.append(.init(start: range.location, length: added, style: inherited)) }
        // Prefix, insertion and suffix are already in source order.
        var merged: [DocumentStyleSpan] = []
        merged.reserveCapacity(mapped.count)
        for span in mapped {
            if let last = merged.last, last.start + last.length == span.start, last.style == span.style {
                merged[merged.count - 1].length += span.length
            } else { merged.append(span) }
        }
        var paragraphIndex = 0
        let sourceHasTrailingLF = units.last == 10
        let remappedParagraphs = Self.lineRanges(in: text).compactMap { line -> DocumentParagraph? in
            let offset: Int
            if line.location < range.location { offset = line.location }
            else if line.location < range.location + added { offset = range.location }
            else { offset = line.location - delta }
            while paragraphIndex + 1 < paragraphs.count, paragraphs[paragraphIndex + 1].start <= offset { paragraphIndex += 1 }
            guard paragraphIndex < paragraphs.count else { return nil }
            var paragraph = paragraphs[paragraphIndex]
            let atFinalBoundary = line.length == 0 && !sourceHasTrailingLF
                && offset == units.count && paragraph.start + paragraph.length == offset
            guard paragraph.start <= offset,
                  offset <= paragraph.start + max(0, paragraph.length - 1) || atFinalBoundary else { return nil }
            paragraph.start = line.location; paragraph.length = line.length
            return paragraph
        }
        return try DocumentFormatting(sourceText: text, spans: merged, paragraphs: remappedParagraphs).validated(for: text)
    }

    /// Original-coordinate edits. Typography usually preserves every LF: in
    /// that case remap all runs in one sweep and retain the paragraph identities.
    /// Edits changing paragraph boundaries retain the exact sequential behavior.
    public func replacingAll(_ replacements: [TextReplacement]) throws -> DocumentFormatting {
        guard spans.count <= 20_000, paragraphs.count <= 20_000 else { throw DocumentFormattingError.tooComplex }
        let units = Array(sourceText.utf16)
        try validateContents(in: units)
        let ordered = try TextMutation.ordered(replacements, in: units)
        guard !ordered.isEmpty else { return self }
        func changesParagraphs(_ edit: TextReplacement) -> Bool {
            edit.replacement.utf16.contains(10) || units[edit.range.start..<edit.range.start + edit.range.length].contains(10)
        }
        if ordered.contains(where: changesParagraphs) {
            var result = self
            var pending: [TextReplacement] = []
            for edit in ordered.reversed() {
                if changesParagraphs(edit) {
                    if !pending.isEmpty { result = try result.replacingAll(pending); pending.removeAll(keepingCapacity: true) }
                    result = try result.replacingCharacters(in: NSRange(location: edit.range.start, length: edit.range.length), with: edit.replacement)
                } else { pending.append(edit) }
            }
            if !pending.isEmpty { result = try result.replacingAll(pending) }
            return result
        }
        let text = TextMutation.applying(ordered, to: units)
        var mapped: [DocumentStyleSpan] = []
        mapped.reserveCapacity(spans.count + ordered.count)
        var spanIndex = 0, cursor = 0, delta = 0
        func append(_ start: Int, _ length: Int, _ style: DocumentTextStyle) {
            guard length > 0 else { return }
            if let last = mapped.last, last.start + last.length == start, last.style == style {
                mapped[mapped.count - 1].length += length
            } else { mapped.append(.init(start: start, length: length, style: style)) }
        }
        func copy(_ start: Int, _ end: Int, shiftedBy delta: Int) {
            while spanIndex < spans.count, spans[spanIndex].start + spans[spanIndex].length <= start { spanIndex += 1 }
            while spanIndex < spans.count, spans[spanIndex].start < end {
                let span = spans[spanIndex], limit = span.start + span.length
                let lower = max(start, span.start), upper = min(end, limit)
                append(lower + delta, upper - lower, span.style)
                if limit <= end { spanIndex += 1 } else { break }
            }
        }
        for edit in ordered {
            let start = edit.range.start, end = start + edit.range.length
            copy(cursor, start, shiftedBy: delta)
            while spanIndex < spans.count, spans[spanIndex].start + spans[spanIndex].length <= start { spanIndex += 1 }
            let inherited: DocumentTextStyle?
            if spanIndex < spans.count, spans[spanIndex].start <= start {
                inherited = spans[spanIndex].style
            } else if edit.range.length == 0, spanIndex > 0,
                      spans[spanIndex - 1].start + spans[spanIndex - 1].length == start {
                inherited = spans[spanIndex - 1].style
            } else { inherited = nil }
            let added = edit.replacement.utf16.count
            if let inherited { append(start + delta, added, inherited) }
            cursor = end; delta += added - edit.range.length
        }
        copy(cursor, units.count, shiftedBy: delta)
        let oldLines = Self.lineRanges(in: sourceText), newLines = Self.lineRanges(in: text)
        var lineIndex = 0
        let mappedParagraphs = paragraphs.map { original -> DocumentParagraph in
            while oldLines[lineIndex].location < original.start { lineIndex += 1 }
            var result = original
            result.start = newLines[lineIndex].location; result.length = newLines[lineIndex].length
            return result
        }
        return try DocumentFormatting(sourceText: text, spans: mapped, paragraphs: mappedParagraphs).validated(for: text)
    }

    /// Smallest scalar-safe replacement, used for typing and whole-version rewrites.
    public func updatingText(to text: String) throws -> DocumentFormatting {
        let old = Array(sourceText.utf16), new = Array(text.utf16)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        if prefix > 0, prefix < old.count, (0xDC00...0xDFFF).contains(old[prefix]) { prefix -= 1 }
        while suffix < min(old.count - prefix, new.count - prefix), old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        if suffix > 0, (0xDC00...0xDFFF).contains(old[old.count - suffix]) { suffix -= 1 }
        return try replacingCharacters(in: NSRange(location: prefix, length: old.count - prefix - suffix),
            with: String(decoding: new[prefix..<new.count - suffix], as: UTF16.self))
    }
}

#if os(macOS)
import AppKit

/// Only these attributes cross the editor boundary. Layout-manager decorations,
/// links, file wrappers, images and arbitrary attributed-string keys never do.
@MainActor
public enum RichDocumentCodec {
    public static let headingKey = NSAttributedString.Key("SillageHeadingLevel")
    public static let listKindKey = NSAttributedString.Key("SillageListKind")
    public static let listLevelKey = NSAttributedString.Key("SillageListLevel")

    public static func base(size: Double = 16) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5; paragraph.paragraphSpacing = 12
        return [.font: NSFont.systemFont(ofSize: CGFloat(size)), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    public static func attributes(_ style: DocumentTextStyle, size: Double = 16) -> [NSAttributedString.Key: Any] {
        var result = base(size: size)
        var font = style.fontFamily.flatMap {
            NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: CGFloat(style.fontSize ?? size))
                ?? NSFont(name: $0, size: CGFloat(style.fontSize ?? size))
        } ?? NSFont.systemFont(ofSize: CGFloat(style.fontSize ?? size))
        if style.bold == true { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if style.italic == true { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        result[.font] = font
        if let color = style.foregroundColor { result[.foregroundColor] = self.color(color) }
        result[.underlineStyle] = style.underline == true ? NSUnderlineStyle.single.rawValue : 0
        result[.strikethroughStyle] = style.strikethrough == true ? NSUnderlineStyle.single.rawValue : 0
        return result
    }

    public static func color(_ hex: String) -> NSColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    public static func attributed(text: String, formatting: DocumentFormatting?, size: Double = 16) -> NSAttributedString {
        let value = NSMutableAttributedString(string: text, attributes: base(size: size))
        guard let formatting = try? formatting?.validated(for: text) else { return value }
        for paragraph in formatting.paragraphs where paragraph.length > 0 {
            var attrs = paragraphAttributes(paragraph, preserving: base(size: size))
            if let heading = paragraph.headingLevel {
                attrs[headingKey] = heading
                attrs[.font] = NSFont.boldSystemFont(ofSize: CGFloat(max(size, 30 - Double(heading) * 2)))
            }
            value.addAttributes(attrs, range: NSRange(location: paragraph.start, length: paragraph.length))
        }
        for span in formatting.spans {
            // Paragraph styles and semantic keys belong to paragraphs, not runs.
            var attrs = attributes(span.style, size: size)
            attrs.removeValue(forKey: .paragraphStyle)
            attrs[.underlineStyle] = span.style.underline == true ? NSUnderlineStyle.single.rawValue : 0
            attrs[.strikethroughStyle] = span.style.strikethrough == true ? NSUnderlineStyle.single.rawValue : 0
            value.addAttributes(attrs, range: NSRange(location: span.start, length: span.length))
        }
        return value
    }

    /// Restore paragraph semantics without replacing character attributes or
    /// unrelated paragraph settings. No character (including the preceding LF)
    /// is used as storage for a zero-length paragraph.
    public static func paragraphAttributes(_ paragraph: DocumentParagraph,
                                           preserving attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var attrs = attributes
        let style = ((attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        switch paragraph.alignment {
        case .center: style.alignment = .center
        case .right: style.alignment = .right
        case .justified: style.alignment = .justified
        default: style.alignment = .left
        }
        let level = min(8, max(0, paragraph.listLevel ?? 0))
        style.textLists = paragraph.listKind.map { kind in
            (0...level).map { _ in NSTextList(markerFormat: kind == .bullet ? .disc : .decimal, options: 0) }
        } ?? []
        style.headIndent = paragraph.listKind == nil ? 0 : CGFloat(24 * (level + 1))
        style.firstLineHeadIndent = paragraph.listKind == nil ? 0 : CGFloat(24 * level)
        attrs[.paragraphStyle] = style
        attrs[headingKey] = paragraph.headingLevel
        attrs[listKindKey] = paragraph.listKind?.rawValue
        attrs[listLevelKey] = paragraph.listKind == nil ? nil : level
        return attrs
    }

    /// The caller retains these attributes separately and installs them in
    /// NSTextView.typingAttributes when the caret enters the empty last line.
    public static func finalParagraphAttributes(text: String, formatting: DocumentFormatting?, size: Double = 16,
                                               preserving attributes: [NSAttributedString.Key: Any]? = nil) -> [NSAttributedString.Key: Any]? {
        guard let paragraph = (try? formatting?.validated(for: text))?.finalEmptyParagraph else { return nil }
        var attrs = paragraphAttributes(paragraph, preserving: attributes ?? base(size: size))
        if let heading = paragraph.headingLevel, attributes == nil || attributes?[headingKey] as? Int != heading {
            attrs[.font] = NSFont.boldSystemFont(ofSize: CGFloat(max(size, 30 - Double(heading) * 2)))
        }
        return attrs
    }

    public static func style(_ attrs: [NSAttributedString.Key: Any]) -> DocumentTextStyle {
        let font = attrs[.font] as? NSFont
        let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
        var result = DocumentTextStyle(bold: traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask),
            underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
            strikethrough: (attrs[.strikethroughStyle] as? Int ?? 0) != 0,
            fontFamily: font?.familyName, fontSize: font.map { Double($0.pointSize) })
        if let originalColor = attrs[.foregroundColor] as? NSColor, originalColor != NSColor.labelColor,
           let color = originalColor.usingColorSpace(.sRGB) {
            func component(_ value: CGFloat) -> Int { min(255, max(0, Int((value * 255).rounded()))) }
            result.foregroundColor = String(format: "#%02X%02X%02X", component(color.redComponent), component(color.greenComponent), component(color.blueComponent))
        }
        return result
    }

    public static func formatting(_ value: NSAttributedString,
                                  finalParagraphAttributes: [NSAttributedString.Key: Any]? = nil) throws -> DocumentFormatting {
        var spans: [DocumentStyleSpan] = []
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attrs, range, _ in
            let style = style(attrs)
            if let last = spans.last, last.start + last.length == range.location, last.style == style {
                spans[spans.count - 1].length += range.length
            } else { spans.append(.init(start: range.location, length: range.length, style: style)) }
        }
        let paragraphs = DocumentFormatting.lineRanges(in: value.string).compactMap { range -> DocumentParagraph? in
            let attrs: [NSAttributedString.Key: Any]
            if range.length == 0 {
                guard let finalParagraphAttributes else { return nil }
                attrs = finalParagraphAttributes
            } else {
                attrs = value.attributes(at: range.location, effectiveRange: nil)
            }
            let style = attrs[.paragraphStyle] as? NSParagraphStyle
            let alignment: DocumentAlignment?
            switch style?.alignment {
            case .center: alignment = .center
            case .right: alignment = .right
            case .justified: alignment = .justified
            default: alignment = .left
            }
            let lists = style?.textLists ?? []
            let kind = (attrs[listKindKey] as? String).flatMap(DocumentListKind.init(rawValue:))
                ?? lists.last.map { $0.markerFormat == .decimal ? .ordered : .bullet }
            return DocumentParagraph(start: range.location, length: range.length, alignment: alignment,
                headingLevel: attrs[headingKey] as? Int, listKind: kind,
                listLevel: kind == nil ? nil : (attrs[listLevelKey] as? Int ?? max(0, lists.count - 1)))
        }
        return try DocumentFormatting(sourceText: value.string, spans: spans, paragraphs: paragraphs).validated(for: value.string)
    }

    public static func sanitized(_ value: NSAttributedString) throws -> NSAttributedString {
        _ = try formatting(value)
        let clean = NSMutableAttributedString(string: "")
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attrs, range, _ in
            guard attrs[.attachment] == nil else { return }
            let text = (value.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            var safe = attributes(style(attrs))
            if let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle {
                let copy = NSMutableParagraphStyle()
                copy.alignment = paragraph.alignment
                copy.lineSpacing = 5; copy.paragraphSpacing = 12
                copy.textLists = Array(paragraph.textLists.prefix(9))
                safe[.paragraphStyle] = copy
            }
            for key in [headingKey, listKindKey, listLevelKey] { safe[key] = attrs[key] }
            clean.append(NSAttributedString(string: text, attributes: safe))
        }
        _ = try formatting(clean)
        return clean
    }

    public static func pasted(from board: NSPasteboard) throws -> NSAttributedString? {
        // Notre propre HTML est sans perte sur les plages UTF-16. Le rédacteur RTF
        // d'AppKit compose les caractères décomposés à l'écriture, ce qui
        // décalerait les plages partagées avec le moteur : le RTF ne sert que pour
        // les apports venus d'ailleurs.
        if let html = board.data(forType: .html), RichHTMLDocumentImport.isSillageDocument(html) {
            return try RichHTMLDocumentImport.attributed(from: html)
        }
        if let data = board.data(forType: .rtf) {
            guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            return try sanitized(NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))
        }
        if let data = board.data(forType: .html) { return try RichHTMLDocumentImport.attributed(from: data) }
        return board.string(forType: .string).map { NSAttributedString(string: $0, attributes: base()) }
    }

    public static func copy(_ value: NSAttributedString, to pasteboard: NSPasteboard? = nil) throws {
        let board = pasteboard ?? .general
        let safe = try sanitized(value)
        board.clearContents()
        board.setString(safe.string, forType: .string)
        board.setData(try safe.data(from: NSRange(location: 0, length: safe.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]), forType: .rtf)
        board.setData(try html(text: safe.string, formatting: formatting(safe)), forType: .html)
    }

    public static func html(text: String, formatting: DocumentFormatting?) throws -> Data {
        let formatting = try formatting?.validated(for: text)
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\r", with: "&#13;")
        }
        let value = attributed(text: text, formatting: formatting)
        var html = "<!doctype html><html lang=\"fr\"><head><meta charset=\"utf-8\"/><title>Texte Sillage</title></head><body><div data-sillage-document=\"1\">"
        let paragraphByStart = Dictionary(uniqueKeysWithValues: (formatting?.paragraphs ?? []).map { ($0.start, $0) })
        for line in DocumentFormatting.lineRanges(in: text) {
            let paragraph = paragraphByStart[line.location]
            var css = "white-space:pre-wrap;margin:0;min-height:1em;"
            if let alignment = paragraph?.alignment { css += "text-align:\(alignment == .justified ? "justify" : alignment.rawValue);" }
            if let kind = paragraph?.listKind {
                css += "display:list-item;list-style-type:\(kind == .ordered ? "decimal" : "disc");margin-left:\(24 * ((paragraph?.listLevel ?? 0) + 1))px;"
            }
            let heading = paragraph?.headingLevel.map { " data-heading=\"\($0)\"" } ?? ""
            let list = paragraph?.listKind.map { " data-list=\"\($0.rawValue)\" data-level=\"\(paragraph?.listLevel ?? 0)\"" } ?? ""
            html += "<div data-sillage-paragraph=\"1\"\(heading)\(list) style=\"\(css)\">"
            value.enumerateAttributes(in: line) { attrs, range, _ in
                let style = style(attrs)
                var run = ""
                if style.bold == true { run += "font-weight:bold;" }
                if style.italic == true { run += "font-style:italic;" }
                var decorations: [String] = []
                if style.underline == true { decorations.append("underline") }
                if style.strikethrough == true { decorations.append("line-through") }
                if !decorations.isEmpty { run += "text-decoration:\(decorations.joined(separator: " "));" }
                if let family = style.fontFamily {
                    let safeFamily = family.filter { !"\\'\";{}".contains($0) }
                    run += "font-family:'\(safeFamily)';"
                }
                if let size = style.fontSize { run += "font-size:\(size)pt;" }
                if let color = style.foregroundColor { run += "color:\(color);" }
                html += "<span style=\"\(escape(run))\">\(escape((text as NSString).substring(with: range)))</span>"
            }
            html += "</div>"
        }
        return Data((html + "</div></body></html>").utf8)
    }
}

/// Text-only HTML traversal; no WebKit, resource loaders, CSS URLs or scripts.
@MainActor
public enum RichHTMLDocumentImport {
    /// Nos exports portent ce marqueur ; ce sont les seuls à garantir les plages.
    static func isSillageDocument(_ data: Data) -> Bool {
        data.count <= 8 * 1024 * 1024 && String(decoding: data, as: UTF8.self).contains("data-sillage-document")
    }

    /// HTML arrives in whatever the authoring application wrote. Valid UTF-8 is
    /// kept as it is; a legacy single-byte document is read as Windows-1252,
    /// then ISO-Latin-1, instead of turning into replacement characters. The
    /// second value is what the tidy pass gets: tidy ignores every charset
    /// declaration and guesses a legacy encoding from the raw bytes, so it only
    /// ever sees re-encoded UTF-8 introduced by a byte-order mark.
    static func decode(_ data: Data) -> (text: String, utf8: Data) {
        var payload = data
        var encoding: String.Encoding = .utf8
        if payload.starts(with: [0xEF, 0xBB, 0xBF]) { payload = payload.dropFirst(3) }
        else if payload.starts(with: [0xFF, 0xFE]) { payload = payload.dropFirst(2); encoding = .utf16LittleEndian }
        else if payload.starts(with: [0xFE, 0xFF]) { payload = payload.dropFirst(2); encoding = .utf16BigEndian }
        else if String(data: payload, encoding: .utf8) == nil { encoding = .windowsCP1252 }
        let text = String(data: payload, encoding: encoding)
            ?? String(data: payload, encoding: .isoLatin1)
            ?? String(decoding: payload, as: UTF8.self)
        return (text, Data([0xEF, 0xBB, 0xBF] + Array(text.utf8)))
    }

    public static func attributed(from data: Data) throws -> NSAttributedString {
        guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        // Null removal makes the declaration scan cover UTF-16/32 in either
        // byte order as well as ASCII-compatible HTML encodings.
        let (decoded, tidyData) = decode(data)
        let source = decoded.replacingOccurrences(of: "\u{0}", with: "")
        let declarations = source.replacingOccurrences(of: "<!doctype[ \t\r\n]+html[ \t\r\n]*>", with: "", options: [.regularExpression, .caseInsensitive])
        if declarations.range(of: "<!ENTITY|<!DOCTYPE", options: [.regularExpression, .caseInsensitive]) != nil { throw CocoaError(.fileReadCorruptFile) }
        // libxml2 guesses a legacy encoding for raw HTML bytes and its tidy pass
        // rewrites tabs and newlines, which corrupts a UTF-8 export of our own
        // text. Parse the decoded text as XML first: well-formed documents keep
        // their exact content. Messy HTML still needs tidy's fix-up.
        let document: XMLDocument
        if let strict = try? XMLDocument(xmlString: declarations, options: [.nodeLoadExternalEntitiesNever]) {
            document = strict
        } else {
            document = try XMLDocument(data: tidyData, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        }
        guard let root = document.rootElement() else { throw CocoaError(.fileReadCorruptFile) }
        let result = NSMutableAttributedString(string: "")
        var count = 0
        // Recognize the exported wrapper in the parsed tree. A comment or a
        // quoted attribute elsewhere must not disable ordinary HTML line breaks.
        let body = root.elements(forName: "body").first ?? root
        let contents = (body.children ?? []).filter {
            $0.kind == .element || ($0.kind == .text && !($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        let wrapper = contents.count == 1 ? contents.first as? XMLElement : nil
        let exact = wrapper?.name?.lowercased() == "div" && wrapper?.attribute(forName: "data-sillage-document")?.stringValue == "1"
        var automaticTrailingBreak = false
        let blocks: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "tr", "section", "article", "ul", "ol"]
        func append(_ text: String, _ attrs: [NSAttributedString.Key: Any]) throws {
            guard result.length + text.utf16.count <= 500_000 else { throw CocoaError(.fileReadTooLarge) }
            result.append(NSAttributedString(string: text, attributes: attrs))
            if !text.isEmpty { automaticTrailingBreak = false }
        }
        func hasNextSillageParagraph(_ node: XMLNode) -> Bool {
            var sibling = node.nextSibling
            while let current = sibling {
                if current.kind == .element,
                   (current as? XMLElement)?.attribute(forName: "data-sillage-paragraph")?.stringValue == "1" { return true }
                sibling = current.nextSibling
            }
            return false
        }
        func visit(_ node: XMLNode, attrs inherited: [NSAttributedString.Key: Any], preserve: Bool, list: DocumentListKind?, level: Int, depth: Int) throws {
            count += 1
            guard count <= 100_000, depth <= 128 else { throw CocoaError(.fileReadTooLarge) }
            if node.kind == .text {
                var text = node.stringValue ?? ""
                if !preserve {
                    text = text.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
                    if result.length == 0 || result.string.hasSuffix("\n") || result.string.hasSuffix(" ") { text = String(text.drop(while: { $0 == " " })) }
                }
                try append(text, inherited); return
            }
            guard node.kind == .element else { return }
            let tag = (node.localName ?? node.name ?? "").lowercased()
            if ["head", "script", "style", "template", "img", "object", "iframe", "embed", "svg", "link"].contains(tag) { return }
            let element = node as? XMLElement
            func attribute(_ name: String) -> String? { element?.attribute(forName: name)?.stringValue }
            var attrs = inherited
            var style = RichDocumentCodec.style(attrs)
            if ["b", "strong"].contains(tag) { style.bold = true }
            if ["i", "em"].contains(tag) { style.italic = true }
            if tag == "u" { style.underline = true }
            if ["s", "strike", "del"].contains(tag) { style.strikethrough = true }
            let css = Dictionary((attribute("style") ?? "").split(separator: ";").compactMap { declaration -> (String, String)? in
                let pieces = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                return pieces.count == 2 ? (pieces[0].lowercased(), pieces[1]) : nil
            }, uniquingKeysWith: { _, last in last })
            if let weight = css["font-weight"] { style.bold = weight == "bold" || (Int(weight) ?? 0) >= 600 }
            if let italic = css["font-style"] { style.italic = italic == "italic" || italic == "oblique" }
            if let decoration = css["text-decoration"] { style.underline = decoration.contains("underline"); style.strikethrough = decoration.contains("line-through") }
            if let family = css["font-family"] ?? attribute("face") { style.fontFamily = family.split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " '\"")) } }
            if let size = css["font-size"] {
                let number = Double(size.replacingOccurrences(of: "pt", with: "").replacingOccurrences(of: "px", with: ""))
                if let number { style.fontSize = size.hasSuffix("px") ? number * 0.75 : number }
            }
            if let color = css["color"] ?? attribute("color"), color.range(of: "\\A#[0-9a-fA-F]{6}\\z", options: .regularExpression) != nil { style.foregroundColor = color }
            _ = try DocumentFormatting(sourceText: "x", spans: [.init(start: 0, length: 1, style: style)]).validated(for: "x")
            var run = RichDocumentCodec.attributes(style)
            run.removeValue(forKey: .paragraphStyle)
            attrs.merge(run, uniquingKeysWith: { _, new in new })
            let paragraph = ((attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            switch css["text-align"] ?? attribute("align") {
            case "center": paragraph.alignment = .center
            case "right": paragraph.alignment = .right
            case "justify": paragraph.alignment = .justified
            case "left": paragraph.alignment = .left
            default: break
            }
            let heading = (tag.count == 2 && tag.hasPrefix("h") ? Int(tag.dropFirst()) : nil) ?? attribute("data-heading").flatMap(Int.init)
            if let heading, (1...6).contains(heading) {
                attrs[RichDocumentCodec.headingKey] = heading
                if css["font-size"] == nil { attrs[.font] = NSFont.boldSystemFont(ofSize: CGFloat(30 - heading * 2)) }
            }
            let newList: DocumentListKind? = tag == "ol" ? .ordered : tag == "ul" ? .bullet : list
            let newLevel = (tag == "ol" || tag == "ul") ? level + 1 : level
            let itemKind = attribute("data-list").flatMap(DocumentListKind.init(rawValue:)) ?? (tag == "li" ? list : nil)
            if let itemKind {
                let itemLevel = min(8, max(0, attribute("data-level").flatMap(Int.init) ?? level - 1))
                attrs[RichDocumentCodec.listKindKey] = itemKind.rawValue; attrs[RichDocumentCodec.listLevelKey] = itemLevel
                paragraph.textLists = (0...itemLevel).map { _ in NSTextList(markerFormat: itemKind == .ordered ? .decimal : .disc, options: 0) }
            }
            attrs[.paragraphStyle] = paragraph
            func lineBreak() throws {
                // A block boundary swallows the whitespace text node that the
                // tidy pass injects around it, like a browser collapses it.
                if !preserve, result.string.hasSuffix(" ") {
                    result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
                }
                if result.length > 0, !result.string.hasSuffix("\n") {
                    try append("\n", attrs)
                    automaticTrailingBreak = true
                }
            }
            if tag == "br" { try append("\n", attrs); return }
            if !exact, blocks.contains(tag) { try lineBreak() }
            for child in node.children ?? [] { try visit(child, attrs: attrs, preserve: exact || preserve || tag == "pre" || (css["white-space"]?.hasPrefix("pre") ?? false), list: newList, level: newLevel, depth: depth + 1) }
            if !exact, blocks.contains(tag) { try lineBreak() }
            // A Sillage paragraph div holds one LF-terminated paragraph without
            // its break. The tidy pass used to inject that break; a strict parse
            // has to restore it between consecutive paragraphs.
            if exact, attribute("data-sillage-paragraph") == "1",
               !result.string.hasSuffix("\n"), hasNextSillageParagraph(node) { try append("\n", attrs) }
        }
        try visit(root, attrs: RichDocumentCodec.base(), preserve: exact, list: nil, level: 0, depth: 0)
        if !exact, automaticTrailingBreak { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
        return try RichDocumentCodec.sanitized(result)
    }
}

#endif
