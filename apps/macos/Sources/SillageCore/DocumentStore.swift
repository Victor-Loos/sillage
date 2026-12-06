import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct DocumentSnapshot: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var title: String
    public var text: String
    public var updatedAt: Date
    public var formatting: DocumentFormatting?

    public init(id: UUID = UUID(), title: String = "Sans titre", text: String = "", updatedAt: Date = Date(), formatting: DocumentFormatting? = nil) {
        self.id = id
        self.title = title
        self.text = text
        self.updatedAt = updatedAt
        self.formatting = try? formatting?.validated(for: text)
    }

    private enum CodingKeys: String, CodingKey { case id, title, text, updatedAt, formatting }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        text = try values.decode(String.self, forKey: .text)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        // A damaged style payload must not make otherwise recoverable text
        // disappear or replace it with an older backup.
        let candidate = try? values.decodeIfPresent(DocumentFormatting.self, forKey: .formatting)
        formatting = try? candidate?.validated(for: text)
    }

    public static func == (lhs: DocumentSnapshot, rhs: DocumentSnapshot) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.updatedAt == rhs.updatedAt &&
            lhs.text.utf16.elementsEqual(rhs.text.utf16) && lhs.formatting == rhs.formatting
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id); hasher.combine(title); hasher.combine(updatedAt)
        for unit in text.utf16 { hasher.combine(unit) }
        hasher.combine(formatting)
    }
}

public enum DocumentStoreError: Error, Sendable, Equatable, LocalizedError {
    case nonFileDirectory
    case unsafeFile(String)

    public var errorDescription: String? {
        switch self {
        case .nonFileDirectory: return "Le dossier des documents doit être un dossier local."
        case .unsafeFile(let name): return "Le fichier « \(name) » n’est pas un document ordinaire."
        }
    }
}

/// One atomic JSON file per document, with the preceding valid revision in .backup.
/// A new document also gets a backup. Corrupt files are retained as .corrupt-UUID;
/// listing restores a valid backup and continues past an unrecoverable document.
/// Use one store instance per directory to serialize writes from the application.
public actor DocumentStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func list() throws -> [DocumentSnapshot] {
        try ensureDirectory()
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        let ids = Set(files.compactMap { url -> UUID? in
            guard url.pathExtension == "json" || url.pathExtension == "backup" else { return nil }
            return UUID(uuidString: url.deletingPathExtension().lastPathComponent)
        })
        var documents: [DocumentSnapshot] = []
        for id in ids {
            let primary = fileURL(id: id)
            switch try read(primary, expectedID: id) {
            case .valid(let snapshot, _):
                documents.append(snapshot)
            case .missing, .corrupt:
                if case .valid(let snapshot, let data) = try read(backupURL(id: id), expectedID: id) {
                    try quarantineIfPresent(primary)
                    try data.write(to: primary, options: .atomic)
                    documents.append(snapshot)
                } else {
                    try quarantineIfPresent(primary)
                    try quarantineIfPresent(backupURL(id: id))
                }
            }
        }
        return documents.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    public func save(_ document: DocumentSnapshot) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var safe = document
        safe.formatting = try? document.formatting?.validated(for: document.text)
        let data = try encoder.encode(safe)
        let primary = fileURL(id: document.id)
        let backup = backupURL(id: document.id)
        let previous = try read(primary, expectedID: document.id)
        let backupData: Data
        switch previous {
        case .valid(_, let previousData):
            backupData = previousData
            // This destination will be replaced, so only its file type matters.
            // Reading and decoding its older text/styles wastes a full revision.
            if let handle = try openRegularFile(backup) { try handle.close() }
        case .missing, .corrupt:
            if case .valid(_, let previousData) = try read(backup, expectedID: document.id) {
                backupData = previousData
            } else {
                backupData = data
            }
        }
        try backupData.write(to: backup, options: .atomic)
        if case .corrupt = previous { try quarantineIfPresent(primary) }
        try data.write(to: primary, options: .atomic)
    }

    /// Removes the backup first, so an interrupted delete cannot resurrect a
    /// document whose primary file was already removed. Missing IDs are harmless.
    public func delete(id: UUID) throws {
        try ensureDirectory()
        for url in [backupURL(id: id), fileURL(id: id)] {
            if let handle = try openRegularFile(url) { try handle.close() }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
        // Quarantined revisions still contain text; deleting a document removes
        // its quarantines too, without touching other documents.
        let prefix = id.uuidString.lowercased() + "."
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in files where url.lastPathComponent.hasPrefix(prefix) && url.lastPathComponent.contains(".corrupt-") {
            try FileManager.default.removeItem(at: url)
        }
    }

    private enum StoredFile {
        case missing
        case corrupt
        case valid(DocumentSnapshot, Data)
    }

    private func ensureDirectory() throws {
        guard directory.isFileURL else { throw DocumentStoreError.nonFileDirectory }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
    }

    private func backupURL(id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("backup")
    }

    private func openRegularFile(_ url: URL) throws -> FileHandle? {
        // Validate the opened object, not an earlier path lookup. Otherwise a
        // replacement between stat and Data(contentsOf:) can follow a symlink
        // or block on a FIFO. Keep this descriptor for the entire read.
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { return nil }
            if code == ELOOP { throw DocumentStoreError.unsafeFile(url.lastPathComponent) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno
            try? handle.close()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            try? handle.close()
            throw DocumentStoreError.unsafeFile(url.lastPathComponent)
        }
        return handle
    }

    private func read(_ url: URL, expectedID: UUID) throws -> StoredFile {
        guard let handle = try openRegularFile(url) else { return .missing }
        defer { try? handle.close() }
        let data = try handle.readToEnd() ?? Data()
        do {
            let document = try JSONDecoder().decode(DocumentSnapshot.self, from: data)
            guard document.id == expectedID else { return .corrupt }
            return .valid(document, data)
        } catch is DecodingError {
            return .corrupt
        }
    }

    private func quarantineIfPresent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            let quarantine = url.appendingPathExtension("corrupt-" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: quarantine)
        }
    }
}
