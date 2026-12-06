import Foundation
import XCTest
import SillageCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class DocumentStoreTests: XCTestCase, @unchecked Sendable {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sillage-store-" + UUID().uuidString)
    }

    private func primary(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased() + ".json")
    }

    func testOldSnapshotDecodeAndRichBackupRecoveryDiscardStaleStyles() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let text = "e\u{301} 😀\nTitre"
        let formatting = DocumentFormatting(sourceText: text, spans: [.init(start: 0, length: 5, style: .init(bold: true, fontSize: 14))], paragraphs: [.init(start: 6, length: 5, headingLevel: 2)])
        var snapshot = DocumentSnapshot(text: text, formatting: formatting)
        let data = try JSONEncoder().encode(snapshot)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "formatting")
        let legacy = try JSONDecoder().decode(DocumentSnapshot.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.formatting)
        XCTAssertEqual(Array(legacy.text.utf16), Array(text.utf16))
        try await store.save(snapshot)
        snapshot.text = "Edited"
        try await store.save(snapshot)
        let saved = try await store.list()
        XCTAssertNil(saved.first?.formatting)
        try Data("corrupt".utf8).write(to: primary(snapshot.id, in: directory))
        let restored = try await store.list()
        XCTAssertEqual(restored.first?.formatting, formatting)
        XCTAssertEqual(Array(try XCTUnwrap(restored.first).text.utf16), Array(text.utf16))
    }

    func testMalformedStylePayloadKeepsCurrentTextInsteadOfFallingBackToBackup() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let snapshot = DocumentSnapshot(text: "Texte à garder 😀")
        try await store.save(snapshot)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        json["formatting"] = ["sourceText": snapshot.text, "spans": [], "paragraphs": [["start": 0, "length": 17, "alignment": "hostile"]]]
        try JSONSerialization.data(withJSONObject: json).write(to: primary(snapshot.id, in: directory))
        let recovered = try await store.list()
        XCTAssertEqual(recovered.first?.text, snapshot.text)
        XCTAssertNil(recovered.first?.formatting)
    }

    func testFormattingOnlyRevisionIsSavedAndPreviousFormattingCanBeRecovered() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let text = "e\u{301} 😀\n"
        let original = DocumentFormatting(sourceText: text, spans: [.init(start: 0, length: 5, style: .init(bold: true))])
        var snapshot = DocumentSnapshot(text: text, formatting: original)
        try await store.save(snapshot)
        let revised = DocumentFormatting(sourceText: text, spans: [.init(start: 0, length: 5, style: .init(italic: true, foregroundColor: "#246C50"))])
        snapshot.formatting = revised
        snapshot.updatedAt = snapshot.updatedAt.addingTimeInterval(1)
        try await store.save(snapshot)
        let saved = try await store.list()
        XCTAssertEqual(saved.first?.formatting, revised)
        XCTAssertEqual(Array(try XCTUnwrap(saved.first).text.utf16), Array(text.utf16))
        try Data("corrupt".utf8).write(to: primary(snapshot.id, in: directory))
        let restored = try await store.list()
        XCTAssertEqual(restored.first?.formatting, original)
        XCTAssertEqual(Array(try XCTUnwrap(restored.first).text.utf16), Array(text.utf16))
    }

    func testSaveReopenUpdateSortDeleteAndUnicodePersistence() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let empty = try await store.list()
        XCTAssertTrue(empty.isEmpty)
        let first = DocumentSnapshot(title: "Été 👩🏽‍💻", text: "L’élève écrit à Noël.\nCafe\u{301} 😀", updatedAt: Date(timeIntervalSince1970: 1_700_000_000.125))
        let second = DocumentSnapshot(title: "Autre", text: "Très récent", updatedAt: first.updatedAt.addingTimeInterval(50))
        try await store.save(first)
        try await store.save(second)
        let reopened = DocumentStore(directory: directory)
        let documents = try await reopened.list()
        XCTAssertEqual(documents, [second, first])
        XCTAssertEqual(Array(documents[1].text.utf16), Array(first.text.utf16))
        var edited = first
        edited.text = "Modifié : œuf, déjà, 😀."
        edited.updatedAt = second.updatedAt.addingTimeInterval(20)
        try await reopened.save(edited)
        let updated = try await store.list()
        XCTAssertEqual(updated, [edited, second])
        try await store.delete(id: edited.id)
        try await store.delete(id: edited.id)
        let remaining = try await reopened.list()
        XCTAssertEqual(remaining, [second])
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary(edited.id, in: directory).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(edited.id.uuidString.lowercased() + ".backup").path))
    }

    func testCorruptPrimaryRestoresPreviousValidRevisionAndKeepsOtherDocuments() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let initial = DocumentSnapshot(title: "À récupérer", text: "Première révision 😀")
        var newer = initial
        newer.text = "Deuxième révision"
        let other = DocumentSnapshot(title: "Intact", text: "Élégance")
        try await store.save(initial)
        try await store.save(newer)
        try await store.save(other)
        try Data("{ fichier tronqué".utf8).write(to: primary(initial.id, in: directory))
        let reopened = DocumentStore(directory: directory)
        let recovered = try await reopened.list()
        XCTAssertEqual(Set(recovered), Set([initial, other]))
        let restored = try JSONDecoder().decode(DocumentSnapshot.self, from: Data(contentsOf: primary(initial.id, in: directory)))
        XCTAssertEqual(restored, initial)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.contains { $0.contains(".corrupt-") })
        try await reopened.delete(id: initial.id)
        let afterDelete = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(afterDelete.contains { $0.hasPrefix(initial.id.uuidString.lowercased()) })
    }

    func testFirstRevisionBackupAlsoRecoversMissingPrimary() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = DocumentSnapshot(text: "😀 déjà sauvegardé")
        let store = DocumentStore(directory: directory)
        try await store.save(snapshot)
        try FileManager.default.removeItem(at: primary(snapshot.id, in: directory))
        let documents = try await store.list()
        XCTAssertEqual(documents, [snapshot])
    }

    func testUnrecoverableCorruptOrMismatchedDocumentsAreQuarantined() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let corruptID = UUID()
        let mismatchID = UUID()
        try Data("pas JSON".utf8).write(to: primary(corruptID, in: directory))
        try JSONEncoder().encode(DocumentSnapshot(text: "Mauvais identifiant")).write(to: primary(mismatchID, in: directory))
        try Data("inconnu".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        let store = DocumentStore(directory: directory)
        let recovered = try await store.list()
        XCTAssertTrue(recovered.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary(corruptID, in: directory).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: primary(mismatchID, in: directory).path))
        let secondList = try await store.list()
        XCTAssertTrue(secondList.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.txt").path))
    }

    func testConcurrentSavesAreSerializedAndRemainDecodable() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let id = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await store.save(DocumentSnapshot(id: id, text: "Révision \(index) 😀"))
                }
            }
            try await group.waitForAll()
        }
        let documents = try await store.list()
        XCTAssertEqual(documents.count, 1)
        XCTAssertTrue(documents[0].text.hasPrefix("Révision "))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 2)
        for filename in files {
            XCTAssertNoThrow(try JSONDecoder().decode(DocumentSnapshot.self, from: Data(contentsOf: directory.appendingPathComponent(filename))))
        }
    }

    func testFilesystemFailureIsThrownAndSymlinksAreRefused() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("pas un dossier".utf8).write(to: directory)
        do {
            _ = try await DocumentStore(directory: directory).list()
            XCTFail("Un chemin de fichier ne doit pas être accepté comme dossier")
        } catch { }
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        let external = directory.appendingPathComponent("outside.txt")
        try Data("À conserver".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: primary(id, in: directory), withDestinationURL: external)
        do {
            try await DocumentStore(directory: directory).save(DocumentSnapshot(id: id))
            XCTFail("Un lien symbolique ne doit pas être suivi")
        } catch let error as DocumentStoreError {
            XCTAssertEqual(error, .unsafeFile(primary(id, in: directory).lastPathComponent))
        }
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "À conserver")
    }

    func testFIFOIsRejectedWithoutBlockingOrDestroyingTheRecoverableBackup() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        let snapshot = DocumentSnapshot(text: "Sauvegarde à conserver e\u{301} 😀")
        try await store.save(snapshot)
        let path = primary(snapshot.id, in: directory)
        try FileManager.default.removeItem(at: path)
        XCTAssertEqual(path.path.withCString { mkfifo($0, 0o600) }, 0)
        do {
            _ = try await store.list()
            XCTFail("Un tube doit être refusé avant lecture")
        } catch let error as DocumentStoreError {
            XCTAssertEqual(error, .unsafeFile(path.lastPathComponent))
        }
        try FileManager.default.removeItem(at: path)
        let recovered = try await store.list()
        XCTAssertEqual(recovered, [snapshot])
    }

    func testReplacingBackupStillRejectsUnsafeDestinationAndPreservesPrimary() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentStore(directory: directory)
        var snapshot = DocumentSnapshot(text: "Révision originale e\u{301} 😀")
        try await store.save(snapshot)
        let backup = directory.appendingPathComponent(snapshot.id.uuidString.lowercased() + ".backup")
        for useSymlink in [false, true] {
            try FileManager.default.removeItem(at: backup)
            if useSymlink {
                try FileManager.default.createSymbolicLink(at: backup, withDestinationURL: primary(snapshot.id, in: directory))
            } else {
                XCTAssertEqual(backup.path.withCString { mkfifo($0, 0o600) }, 0)
            }
            let original = try Data(contentsOf: primary(snapshot.id, in: directory))
            snapshot.text = "Nouvelle révision"
            do { try await store.save(snapshot); XCTFail("Une sauvegarde spéciale doit être refusée") }
            catch let error as DocumentStoreError { XCTAssertEqual(error, .unsafeFile(backup.lastPathComponent)) }
            XCTAssertEqual(try Data(contentsOf: primary(snapshot.id, in: directory)), original)
            // Return to an ordinary backup for the next case.
            try FileManager.default.removeItem(at: backup)
            try original.write(to: backup)
        }
    }
}
