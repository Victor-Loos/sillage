import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum DocumentSourceError: Error, Sendable, LocalizedError {
    case nonLocalFile, nonRegularFile, tooLarge

    public var errorDescription: String? {
        switch self {
        case .nonLocalFile: return "Choisissez un fichier local."
        case .nonRegularFile: return "Choisissez un fichier ordinaire, sans périphérique ni tube."
        case .tooLarge: return "Le fichier dépasse la limite d’import. Importez un extrait plus court."
        }
    }
}

/// Bound the source before decoding it. Nonblocking open also prevents a FIFO
/// selected in a file dialog from stalling the main thread indefinitely.
public enum DocumentImportSource {
    public static func read(_ url: URL, maximumBytes: Int = 8 * 1024 * 1024) throws -> Data {
        guard url.isFileURL else { throw DocumentSourceError.nonLocalFile }
        guard maximumBytes >= 0, maximumBytes < Int.max else { throw DocumentSourceError.tooLarge }
        guard !url.path.utf8.contains(0) else { throw CocoaError(.fileReadInvalidFileName) }
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw DocumentSourceError.nonRegularFile }
        guard info.st_size >= 0, info.st_size <= maximumBytes else { throw DocumentSourceError.tooLarge }
        var result = Data()
        while let chunk = try handle.read(upToCount: min(65_536, maximumBytes + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= maximumBytes else { throw DocumentSourceError.tooLarge }
        }
        return result
    }
}

/// Body text and supported styles, extracted locally from a selected document.
public struct DocumentImportResult: Codable, Sendable, Hashable {
    public var text: String
    public var format: String
    public var warnings: [String]
    public var formatting: DocumentFormatting?

    public init(text: String, format: String, warnings: [String], formatting: DocumentFormatting? = nil) {
        self.text = text
        self.format = format
        self.warnings = warnings
        self.formatting = formatting
    }
}

/// Export the editor's plain text without interpreting Markdown or HTML input.
public enum DocumentExportFormat: String, CaseIterable, Sendable {
    case plainText, markdown, rtf, html, docx

    public var label: String {
        switch self {
        case .plainText: return "Texte brut (.txt)"
        case .markdown: return "Markdown (.md)"
        case .rtf: return "Texte enrichi (.rtf)"
        case .html: return "HTML (.html)"
        case .docx: return "Document Word (.docx)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .plainText: return "txt"
        case .markdown: return "md"
        case .rtf: return "rtf"
        case .html: return "html"
        case .docx: return "docx"
        }
    }

    public func data(for text: String) throws -> Data {
        switch self {
        case .docx:
            throw DocumentExportError.requiresLocalEngine
        case .plainText, .markdown:
            return Data(text.utf8)
        case .html:
            let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
                .replacingOccurrences(of: "\r", with: "&#13;")
            // HTML removes the first LF immediately after <pre>, including an
            // LF produced by a character reference. An inline child prevents
            // that rule from consuming a real leading newline in the editor.
            return Data("<!doctype html><html lang=\"fr\"><head><meta charset=\"utf-8\"/><title>Texte Sillage</title></head><body><pre><span>\(escaped)</span></pre></body></html>".utf8)
        case .rtf:
            // RTF Unicode escapes use signed UTF-16 units (including surrogates).
            var output = "{\\rtf1\\ansi\\ansicpg1252\\uc1 "
            for unit in text.utf16 {
                switch unit {
                case 0x5C, 0x7B, 0x7D: output += "\\" + String(UnicodeScalar(unit)!)
                case 0x09: output += "\\tab "
                case 0x0A: output += "\\par\n"
                case 0x20...0x7E: output += String(UnicodeScalar(unit)!)
                default: output += "\\u\(Int16(bitPattern: unit))?"
                }
            }
            return Data((output + "}").utf8)
        }
    }
}

public struct DocumentExportResult: Codable, Sendable, Hashable {
    public var path: String
    public var format: String
    public var warnings: [String]
    public init(path: String, format: String = "docx", warnings: [String] = []) {
        self.path = path; self.format = format; self.warnings = warnings
    }
}

public enum DocumentExportError: Error, Sendable, LocalizedError {
    case requiresLocalEngine, requestTooLarge
    public var errorDescription: String? {
        switch self {
        case .requiresLocalEngine: return "L’export DOCX nécessite le moteur local."
        case .requestTooLarge: return "Le texte et ses styles dépassent la limite DOCX de 2 Mio par requête. Exportez un extrait plus court, ou choisissez RTF, HTML ou TXT."
        }
    }
}

/// Measure the actual encoded payload, including duplicated source identity.
public struct DocumentExportRequest: Codable, Sendable {
    public var path: String
    public var text: String
    public var formatting: DocumentFormatting?
    public init(path: String, text: String, formatting: DocumentFormatting? = nil) {
        self.path = path; self.text = text; self.formatting = formatting
    }
    public func validate() throws {
        if let formatting { _ = try formatting.validated(for: text) }
        guard try JSONEncoder().encode(self).count <= 2_000_000 - 65_536 else { throw DocumentExportError.requestTooLarge }
    }
}
