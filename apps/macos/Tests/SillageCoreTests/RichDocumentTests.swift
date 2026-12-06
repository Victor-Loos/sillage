import Foundation
import XCTest
import SillageCore
#if os(macOS)
import AppKit
#endif

final class RichDocumentTests: XCTestCase {
    func testExactSourceIdentityDistinguishesNFDFromNFCAndCodable() throws {
        let rich = DocumentFormatting(sourceText: "e\u{301}😀", spans: [.init(start: 0, length: 4, style: .init(bold: true))])
        XCTAssertEqual(try rich.validated(for: "e\u{301}😀"), rich)
        XCTAssertFalse(rich.matches("é😀"))
        XCTAssertThrowsError(try rich.validated(for: "é😀"))
        let other = DocumentFormatting(sourceText: "é😀", spans: rich.spans)
        XCTAssertNotEqual(rich, other)
        XCTAssertEqual(Set([rich, other]).count, 2)
        let restored = try JSONDecoder().decode(DocumentFormatting.self, from: JSONEncoder().encode(rich))
        XCTAssertEqual(restored, rich)
        XCTAssertEqual(Array(restored.sourceText.utf16), Array(rich.sourceText.utf16))
    }

    func testRejectsHostileScalarRangesOverlapsSizesAndParagraphs() {
        let text = "😀e\u{301}\nx"
        for (start, length) in [(-1, 2), (0, 1), (1, 1), (0, Int.max), (Int.max, 1), (0, 0)] {
            XCTAssertThrowsError(try DocumentFormatting(sourceText: text, spans: [.init(start: start, length: length, style: .init())]).validated(for: text))
        }
        let span = DocumentStyleSpan(start: 0, length: 2, style: .init(bold: true))
        XCTAssertThrowsError(try DocumentFormatting(sourceText: text, spans: [span, span]).validated(for: text))
        for style in [DocumentTextStyle(fontSize: .nan), .init(fontSize: .infinity), .init(fontSize: 145), .init(fontFamily: "a\n"), .init(foregroundColor: "red")] {
            XCTAssertThrowsError(try DocumentFormatting(sourceText: text, spans: [.init(start: 0, length: 2, style: style)]).validated(for: text))
        }
        for paragraph in [DocumentParagraph(start: 0, length: 2), .init(start: 0, length: 5, headingLevel: 7), .init(start: 0, length: 5, listLevel: 9)] {
            XCTAssertThrowsError(try DocumentFormatting(sourceText: text, paragraphs: [paragraph]).validated(for: text))
        }
    }

    func testCorrectionsAndTypingPreserveUnaffectedStylesAndExactOffsets() throws {
        let text = "😀 bonjour monde"
        let bold = DocumentTextStyle(bold: true, fontFamily: "Georgia", fontSize: 14)
        let italic = DocumentTextStyle(italic: true, foregroundColor: "#246C50")
        let rich = DocumentFormatting(sourceText: text, spans: [.init(start: 3, length: 7, style: bold), .init(start: 11, length: 5, style: italic)])
        let edited = try rich.replacingCharacters(in: NSRange(location: 3, length: 7), with: "salut")
        XCTAssertEqual(edited.sourceText, "😀 salut monde")
        XCTAssertEqual(edited.spans, [.init(start: 3, length: 5, style: bold), .init(start: 9, length: 5, style: italic)])
        let inserted = try edited.replacingCharacters(in: NSRange(location: 5, length: 0), with: "👩🏽‍💻")
        XCTAssertEqual(inserted.spans.last, .init(start: 16, length: 5, style: italic))
        XCTAssertEqual(try rich.updatingText(to: edited.sourceText), edited)
        XCTAssertThrowsError(try rich.replacingCharacters(in: NSRange(location: 1, length: 1), with: "x"))
    }

    func testMultipleCorrectionsKeepStyleBetweenEdits() throws {
        let text = "aa centre zz"
        let style = DocumentTextStyle(underline: true)
        let value = DocumentFormatting(sourceText: text, spans: [.init(start: 3, length: 6, style: style)])
        let first = try value.replacingCharacters(in: NSRange(location: 10, length: 2), with: "z")
        let second = try first.replacingCharacters(in: NSRange(location: 0, length: 2), with: "a")
        XCTAssertEqual(second.sourceText, "a centre z")
        XCTAssertEqual(second.spans, [.init(start: 2, length: 6, style: style)])
    }

    func testCorrectionOfUnstyledTextDoesNotInheritAdjacentStyle() throws {
        let style = DocumentTextStyle(bold: true)
        let value = DocumentFormatting(sourceText: "ab", spans: [.init(start: 0, length: 1, style: style)])
        let corrected = try value.replacingCharacters(in: NSRange(location: 1, length: 1), with: "e\u{301}😀")
        XCTAssertEqual(Array(corrected.sourceText.utf16), Array("ae\u{301}😀".utf16))
        XCTAssertEqual(corrected.spans, value.spans)
        XCTAssertEqual(try value.updatingText(to: corrected.sourceText), corrected)
        // Typing at the end of a styled run still inherits that run.
        let inserted = try value.replacingCharacters(in: NSRange(location: 1, length: 0), with: "x")
        XCTAssertEqual(inserted.spans, [.init(start: 0, length: 2, style: style)])
    }

    func testParagraphStylesRemapAcrossInsertedAndRemovedLines() throws {
        let value = DocumentFormatting(sourceText: "Titre\nListe\n", paragraphs: [
            .init(start: 0, length: 6, alignment: .center, headingLevel: 2),
            .init(start: 6, length: 6, listKind: .ordered, listLevel: 1),
        ])
        let edited = try value.replacingCharacters(in: NSRange(location: 2, length: 0), with: "\n")
        XCTAssertEqual(edited.paragraphs.map(\.start), [0, 3, 7])
        XCTAssertEqual(edited.paragraphs.map(\.headingLevel), [2, 2, nil])
        XCTAssertEqual(edited.paragraphs.last?.listKind, .ordered)
        XCTAssertEqual(DocumentFormatting.lineRanges(in: "\n\n"), [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1), NSRange(location: 2, length: 0)])
    }

    func testDeletingWholeParagraphKeepsTheSurvivingParagraphStyle() throws {
        let value = DocumentFormatting(sourceText: "Titre\nCorps\nListe", paragraphs: [
            .init(start: 0, length: 6, headingLevel: 2),
            .init(start: 12, length: 5, listKind: .bullet),
        ])
        let withoutHeading = try value.replacingCharacters(in: NSRange(location: 0, length: 6), with: "")
        XCTAssertEqual(withoutHeading.sourceText, "Corps\nListe")
        XCTAssertEqual(withoutHeading.paragraphs, [.init(start: 6, length: 5, listKind: .bullet)])
        let listOnly = try value.replacingCharacters(in: NSRange(location: 0, length: 12), with: "")
        XCTAssertEqual(listOnly.paragraphs, [.init(start: 0, length: 5, listKind: .bullet)])
    }

    func testExportRequestBoundsAndDOCXRequiresRealEngine() throws {
        let text = "e\u{301}😀"
        let formatting = DocumentFormatting(sourceText: text)
        try DocumentExportRequest(path: "/tmp/test.docx", text: text, formatting: formatting).validate()
        XCTAssertThrowsError(try DocumentExportRequest(path: "/tmp/test.docx", text: "changed", formatting: formatting).validate())
        XCTAssertThrowsError(try DocumentExportRequest(path: "/tmp/test.docx", text: String(repeating: "😀", count: 500_000)).validate())
        XCTAssertThrowsError(try DocumentExportFormat.docx.data(for: text))
        let result = DocumentExportResult(path: "/tmp/test.docx")
        XCTAssertEqual(try JSONDecoder().decode(DocumentExportResult.self, from: JSONEncoder().encode(result)), result)
    }

    func testEmptyAndFinalParagraphStylesSurviveJSONAndExactEdits() throws {
        for text in ["", "e\u{301}😀\n", "e\u{301}😀\r\n"] {
            let end = text.utf16.count
            let final = DocumentParagraph(start: end, length: 0, alignment: .right,
                                          headingLevel: 3, listKind: .ordered, listLevel: 2)
            let previous: [DocumentParagraph] = text.isEmpty ? [] : [.init(start: 0, length: end, alignment: .center, headingLevel: 1)]
            let rich = try DocumentFormatting(sourceText: text, paragraphs: previous + [final]).validated(for: text)
            let snapshot = DocumentSnapshot(title: "Fin vide", text: text, formatting: rich)
            let restored = try JSONDecoder().decode(DocumentSnapshot.self, from: JSONEncoder().encode(snapshot))
            XCTAssertEqual(restored.formatting, rich)
            XCTAssertEqual(restored.formatting?.finalEmptyParagraph, final)
            let typed = try rich.replacingCharacters(in: NSRange(location: end, length: 0), with: "Suite\n")
            XCTAssertEqual(typed.finalEmptyParagraph, .init(start: end + 6, length: 0, alignment: .right,
                                                          headingLevel: 3, listKind: .ordered, listLevel: 2))
            XCTAssertEqual(typed.paragraphs.first { $0.start == end }?.headingLevel, 3)
            XCTAssertEqual(try typed.replacingCharacters(in: NSRange(location: end, length: 6), with: ""), rich)
            if !text.isEmpty {
                let corrected = try rich.replacingCharacters(in: NSRange(location: 0, length: 2), with: "é")
                XCTAssertEqual(corrected.finalEmptyParagraph?.start, end - 1)
                XCTAssertEqual(corrected.finalEmptyParagraph?.listLevel, 2)
                XCTAssertEqual(corrected.paragraphs.first?.alignment, .center)
            }
        }
    }

    func testCreatingEmptyLastParagraphInheritsTheEditedParagraph() throws {
        let rich = DocumentFormatting(sourceText: "Titre", paragraphs: [.init(start: 0, length: 5, alignment: .right, headingLevel: 2)])
        for (range, replacement) in [(NSRange(location: 5, length: 0), "\n"), (NSRange(location: 5, length: 0), "\r\n"), (NSRange(location: 0, length: 5), "")] {
            let edited = try rich.replacingCharacters(in: range, with: replacement)
            XCTAssertEqual(edited.finalEmptyParagraph?.alignment, .right)
            XCTAssertEqual(edited.finalEmptyParagraph?.headingLevel, 2)
        }
    }
    #if os(macOS)
    @MainActor
    func testEmptyFinalParagraphUsesExplicitAttributesWithoutChangingPrecedingLF() throws {
        for text in ["", "Précédent\n", "Précédent\r\n"] {
            let end = text.utf16.count
            let paragraphs: [DocumentParagraph] = (text.isEmpty ? [] : [.init(start: 0, length: end, alignment: .center, headingLevel: 1)])
                + [.init(start: end, length: 0, alignment: .right, headingLevel: 3, listKind: .ordered, listLevel: 2)]
            let rich = DocumentFormatting(sourceText: text, paragraphs: paragraphs)
            let storage = RichDocumentCodec.attributed(text: text, formatting: rich)
            let typing = try XCTUnwrap(RichDocumentCodec.finalParagraphAttributes(text: text, formatting: rich))
            let captured = try RichDocumentCodec.formatting(storage, finalParagraphAttributes: typing)
            XCTAssertEqual(captured.finalEmptyParagraph, rich.finalEmptyParagraph)
            XCTAssertEqual(Array(storage.string.utf16), Array(text.utf16))
            XCTAssertNil(try RichDocumentCodec.formatting(storage).finalEmptyParagraph)
            if !text.isEmpty {
                XCTAssertEqual(captured.paragraphs.first?.alignment, .center)
                XCTAssertEqual(captured.paragraphs.first?.headingLevel, 1)
                XCTAssertEqual(storage.attribute(RichDocumentCodec.headingKey, at: end - 1, effectiveRange: nil) as? Int, 1)
            }
        }
    }

    @MainActor
    func testRestoringParagraphSemanticsPreservesCharacterAndOtherParagraphAttributes() {
        let original = NSMutableParagraphStyle()
        original.alignment = .center
        original.lineSpacing = 17
        var attrs = RichDocumentCodec.attributes(.init(italic: true, underline: true, fontSize: 19, foregroundColor: "#246C50"))
        attrs[.paragraphStyle] = original
        attrs[RichDocumentCodec.headingKey] = 2
        let restored = RichDocumentCodec.paragraphAttributes(.init(start: 0, length: 0, alignment: .right, listKind: .bullet, listLevel: 3), preserving: attrs)
        XCTAssertEqual(RichDocumentCodec.style(restored), RichDocumentCodec.style(attrs))
        XCTAssertEqual((restored[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing, 17)
        XCTAssertEqual((restored[.paragraphStyle] as? NSParagraphStyle)?.textLists.count, 4)
        XCTAssertEqual(original.alignment, .center)
        XCTAssertNil(restored[RichDocumentCodec.headingKey])
        var finalAttrs = attrs
        finalAttrs[RichDocumentCodec.headingKey] = 3
        let rich = DocumentFormatting(sourceText: "", paragraphs: [.init(start: 0, length: 0, alignment: .right, headingLevel: 3)])
        let final = RichDocumentCodec.finalParagraphAttributes(text: "", formatting: rich, preserving: finalAttrs)
        XCTAssertEqual(final.map(RichDocumentCodec.style), RichDocumentCodec.style(finalAttrs))
        XCTAssertNil(RichDocumentCodec.finalParagraphAttributes(text: "\n", formatting: rich))
    }

    @MainActor
    func testNativeSupportedAttributesRTFAndHTMLRoundtripNeverPersistDecorations() throws {
        let text = "e\u{301} 😀\tfin\nTitre\nListe"
        let rich = DocumentFormatting(sourceText: text, spans: [
            .init(start: 0, length: 9, style: .init(bold: true, italic: true, underline: true, strikethrough: true, fontFamily: "Georgia", fontSize: 14, foregroundColor: "#246C50")),
        ], paragraphs: [
            .init(start: 0, length: 10, alignment: .right),
            .init(start: 10, length: 6, alignment: .center, headingLevel: 2),
            .init(start: 16, length: 5, listKind: .bullet, listLevel: 0),
        ])
        let value = RichDocumentCodec.attributed(text: text, formatting: rich)
        let captured = try RichDocumentCodec.formatting(value)
        XCTAssertTrue(captured.matches(text))
        XCTAssertEqual(captured.spans.first?.style.bold, true)
        XCTAssertEqual(captured.spans.first?.style.italic, true)
        XCTAssertEqual(captured.spans.first?.style.underline, true)
        XCTAssertEqual(captured.spans.first?.style.strikethrough, true)
        XCTAssertEqual(captured.spans.first?.style.foregroundColor, "#246C50")
        let rtf = try value.data(from: NSRange(location: 0, length: value.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let importedRTF = try RichDocumentCodec.sanitized(NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))
        // Le rédacteur RTF d'AppKit compose les caractères décomposés, et son
        // lecteur materialise les puces de liste en tabulation plus U+2022 sur
        // macOS 15. Le RTF ne peut donc pas rendre le texte à l'identique ; la
        // comparaison se fait sur la forme composée, marqueurs de liste retirés.
        let importedText = importedRTF.string.replacingOccurrences(of: "\t\u{2022}\t", with: "")
        XCTAssertEqual(Array(importedText.precomposedStringWithCanonicalMapping.utf16),
                       Array(text.precomposedStringWithCanonicalMapping.utf16))
        XCTAssertEqual(try RichDocumentCodec.formatting(importedRTF).spans.first?.style.underline, true)
        let html = try RichDocumentCodec.html(text: text, formatting: captured)
        let importedHTML = try RichHTMLDocumentImport.attributed(from: html)
        XCTAssertEqual(Array(importedHTML.string.utf16), Array(text.utf16))
        let htmlStyles = try RichDocumentCodec.formatting(importedHTML)
        XCTAssertEqual(htmlStyles.spans.first?.style.bold, true)
        XCTAssertEqual(htmlStyles.paragraphs[1].headingLevel, 2)
        XCTAssertEqual(htmlStyles.paragraphs[2].listKind, .bullet)
        let view = NSTextView()
        view.textStorage?.setAttributedString(value)
        view.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.red, forCharacterRange: NSRange(location: 0, length: 2))
        view.layoutManager?.addTemporaryAttribute(.underlineColor, value: NSColor.red, forCharacterRange: NSRange(location: 0, length: 2))
        view.layoutManager?.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.double.rawValue, forCharacterRange: NSRange(location: 10, length: 5))
        // Le gestionnaire de mise en page substitue la police de l'emoji dans la
        // storage : les spans ne peuvent plus coïncider après une passe de layout.
        // La garantie à vérifier est celle de la garde : aucun attribut temporaire
        // du layout ne ressort comme du formatage.
        let laidOut = try RichDocumentCodec.formatting(XCTUnwrap(view.textStorage))
        XCTAssertEqual(laidOut.paragraphs.map(\.start), captured.paragraphs.map(\.start))
        XCTAssertFalse(laidOut.spans.contains { $0.style.foregroundColor == "#FF0000" },
                       "La couleur temporaire du layout ne doit pas devenir du formatage")
        XCTAssertFalse(laidOut.spans.contains { $0.start >= 10 && $0.style.underline == true },
                       "Le soulignement temporaire du layout ne doit pas devenir du formatage")
    }

    @MainActor
    func testNativeHTMLStripsResourcesAndSanitizerStripsAttachments() throws {
        let html = Data("<html><body><script src='https://example.invalid/script'>evil()</script><p style='text-align:center'><b>Bonjour</b> <i>monde</i><img src='https://example.invalid/image'></p></body></html>".utf8)
        let value = try RichHTMLDocumentImport.attributed(from: html)
        XCTAssertEqual(value.string, "Bonjour monde")
        let styles = try RichDocumentCodec.formatting(value)
        XCTAssertEqual(styles.spans.first?.style.bold, true)
        XCTAssertEqual(styles.paragraphs.first?.alignment, .center)
        let attachment = NSMutableAttributedString(string: "Texte")
        attachment.append(NSAttributedString(attachment: NSTextAttachment()))
        attachment.addAttribute(.link, value: "https://example.invalid", range: NSRange(location: 0, length: 5))
        let safe = try RichDocumentCodec.sanitized(attachment)
        XCTAssertEqual(safe.string, "Texte")
        XCTAssertNil(safe.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertThrowsError(try RichHTMLDocumentImport.attributed(from: Data("<!DOCTYPE html [<!ENTITY x SYSTEM 'https://example.invalid'>]><p>&x;</p>".utf8)))
    }

    @MainActor
    func testImportedHTMLKeepsLegacyAndUTF8Encodings() throws {
        // Collé depuis une autre application, l’HTML arrive dans l’encodage que
        // l’auteur a écrit, souvent sans aucune déclaration.
        let phrase = "Édition déjà vue, café"
        func legacy(_ text: String, _ encoding: String.Encoding) throws -> Data {
            try XCTUnwrap(text.data(using: encoding), "l’essai déborde de ce jeu de caractères")
        }
        var utf16: [UInt8] = [0xFF, 0xFE]
        for unit in "<html><body><p>\(phrase)</p></body></html>".utf16 { utf16 += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
        let cases: [(String, Data, String)] = [
            ("utf-8 sans déclaration", Data("<html><body><p>\(phrase)</p></body></html>".utf8), phrase),
            ("windows-1252 sans déclaration", try legacy("<html><body><p>\(phrase)</p></body></html>", .windowsCP1252), phrase),
            ("windows-1252 malformé", try legacy("<html><body><p>\(phrase)<p>Suite", .windowsCP1252), "\(phrase)\nSuite"),
            ("iso-latin-1 malformé", try legacy("<html><body><p>\(phrase)<p>Suite", .isoLatin1), "\(phrase)\nSuite"),
            ("utf-8 avec marque d’octet de début", Data([0xEF, 0xBB, 0xBF] + "<html><body><p>\(phrase)</p></body></html>".utf8), phrase),
            ("utf-16 avec marque d’octet de début", Data(utf16), phrase),
        ]
        for (label, data, expected) in cases {
            let value = try RichHTMLDocumentImport.attributed(from: data)
            XCTAssertEqual(value.string, expected, label)
            XCTAssertFalse(value.string.contains("\u{FFFD}"), "\(label) : caractère de remplacement")
        }
    }

    @MainActor
    func testNativeCopyAndHTMLDoNotExposeFontCSSOrAttachmentInjection() throws {
        let text = "e\u{301} 😀 <img src='https://example.invalid'>\n"
        let family = "Georgia';background-image:url(https://example.invalid);/*"
        let formatting = DocumentFormatting(sourceText: text, spans: [.init(start: 0, length: text.utf16.count, style: .init(fontFamily: family))])
        let html = try RichDocumentCodec.html(text: text, formatting: formatting)
        let source = try XCTUnwrap(String(data: html, encoding: .utf8))
        XCTAssertFalse(source.contains("background-image"))
        XCTAssertFalse(source.contains("<img"))
        XCTAssertEqual(Array(try RichHTMLDocumentImport.attributed(from: html).string.utf16), Array(text.utf16))
        let value = NSMutableAttributedString(attributedString: RichDocumentCodec.attributed(text: text, formatting: formatting))
        value.append(NSAttributedString(attachment: NSTextAttachment()))
        value.addAttribute(.link, value: "https://example.invalid", range: NSRange(location: 0, length: 2))
        let board = NSPasteboard(name: NSPasteboard.Name("SillageRichTest-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        try RichDocumentCodec.copy(value, to: board)
        XCTAssertEqual(Array(try XCTUnwrap(board.string(forType: .string)).utf16), Array(text.utf16))
        let copiedHTML = try XCTUnwrap(String(data: XCTUnwrap(board.data(forType: .html)), encoding: .utf8))
        XCTAssertFalse(copiedHTML.contains("<img"))
        let pasted = try XCTUnwrap(RichDocumentCodec.pasted(from: board))
        XCTAssertEqual(Array(pasted.string.utf16), Array(text.utf16))
        XCTAssertNil(pasted.attribute(.attachment, at: 0, effectiveRange: nil))
        XCTAssertNil(pasted.attribute(.link, at: 0, effectiveRange: nil))
    }
    #endif

}
