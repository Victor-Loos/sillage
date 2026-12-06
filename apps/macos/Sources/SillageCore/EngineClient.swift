import Foundation

public enum EngineClientError: Error, Sendable, Equatable, LocalizedError {
    case launchFailed(String)
    case transport(String)
    case unexpectedEOF(stderr: String)
    case invalidResponse(String)
    case mismatchedResponseID(expected: String, received: String?)
    case timeout(seconds: TimeInterval)
    case remote(code: String, message: String)
    case shutDown

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let detail): return "Impossible de lancer le moteur local : \(detail)"
        case .transport(let detail): return "Communication avec le moteur interrompue : \(detail)"
        case .unexpectedEOF(let stderr):
            return stderr.isEmpty ? "Le moteur local a fermé sa sortie." : "Le moteur local s’est arrêté : \(stderr)"
        case .invalidResponse(let detail): return "Réponse du moteur invalide : \(detail)"
        case .mismatchedResponseID: return "L’identifiant de la réponse ne correspond pas à la requête."
        case .timeout(let seconds): return "Le moteur local n’a pas répondu sous \(seconds) secondes."
        case .remote(_, let message): return message
        case .shutDown: return "Le client du moteur local est arrêté."
        }
    }
}

/// A lazy, persistent local JSONL subprocess. Requests are serialized even when
/// called concurrently. No pipe IO runs on the caller's executor/main actor.
/// After a timeout or protocol/pipe failure the next request starts a fresh
/// process; failed requests are never replayed. shutdown() is final.
public actor EngineClient {
    private let pythonURL: URL
    private let scriptURL: URL
    private let dataDirectory: URL
    private let requestTimeout: TimeInterval
    private let maximumResponseBytes: Int
    private var transport: EngineTransport?
    private var generation: UUID?
    private var readerTask: Task<Void, Never>?
    private var active: PendingRequest?
    private var queue: [PendingRequest] = []
    private var isShutdown = false
    private var retiringTransports: [UUID: EngineTransport] = [:]

    /// Timeout includes queueing time and is bounded to 24 hours. Invalid timeout
    /// values use 30 seconds. Response frames are limited to at least 1 KiB.
    public init(pythonURL: URL, scriptURL: URL, dataDirectory: URL,
                requestTimeout: TimeInterval = 30, maximumResponseBytes: Int = 16 * 1_024 * 1_024) {
        self.pythonURL = pythonURL
        self.scriptURL = scriptURL
        self.dataDirectory = dataDirectory
        self.requestTimeout = requestTimeout.isFinite && requestTimeout > 0 ? min(requestTimeout, 86_400) : 30
        self.maximumResponseBytes = max(1_024, maximumResponseBytes)
    }

    deinit {
        readerTask?.cancel()
        transport?.stop()
        for connection in retiringTransports.values { connection.stop() }
    }

    public func analyze(text: String, options: AnalysisOptions = .init()) async throws -> AnalysisResult {
        try await request("analyze", params: AnalyzeParameters(text: text, options: options))
    }

    public func lookup(word: String) async throws -> LookupResult {
        try await request("lookup", params: WordParameters(word: word))
    }

    public func lexicalDetails(word: String, entryID: String? = nil, limit: Int = 60) async throws -> LexicalDetails {
        try await request("lexical_details", params: LexicalDetailsParameters(word: word, entryID: entryID, limit: limit))
    }

    public func exploreSearch(query: String, mode: String = "prefix", filters: ExplorerFilters = .init(), limit: Int = 60) async throws -> ExplorerSearchResult {
        try await request("explore_search", params: ExploreSearchParameters(query: query, mode: mode, filters: filters, limit: limit))
    }

    public func lexicalProfile(word: String, entryID: String? = nil, limit: Int = 40) async throws -> LexicalProfile {
        try await request("lexical_profile", params: LexicalProfileParameters(word: word, entryID: entryID, limit: limit))
    }

    /// An explicit timeout applies only to this request, including queueing.
    public func syntax(text: String, profile: SyntaxProfile = .recommended, requestTimeout: TimeInterval? = nil) async throws -> SyntaxResult {
        let result: SyntaxResult = try await request("syntax", params: SyntaxParameters(text: text, profile: profile.rawValue), timeout: requestTimeout)
        do { try result.validateStructure(in: text) }
        catch { throw EngineClientError.invalidResponse(error.localizedDescription) }
        return result
    }

    public func exportDocument(path: String, text: String, formatting: DocumentFormatting? = nil) async throws -> DocumentExportResult {
        try DocumentExportRequest(path: path, text: text, formatting: formatting).validate()
        let result: DocumentExportResult = try await request("export_document", params: DocumentExportParameters(path: path, text: text, formatting: formatting))
        guard result.format == "docx" else { throw EngineClientError.invalidResponse("Le moteur n’a pas exporté un document DOCX.") }
        return result
    }

    public func search(query: String, mode: String = "prefix", limit: Int = 30) async throws -> SearchResult {
        try await request("search", params: SearchParameters(query: query, limit: limit, mode: mode))
    }

    public func conjugate(verb: String) async throws -> ConjugationResult {
        try await request("conjugate", params: VerbParameters(verb: verb))
    }

    public func guides(query: String = "") async throws -> GuidesResult {
        try await request("guides", params: GuideParameters(query: query.isEmpty ? nil : query))
    }

    public func importDocument(path: String) async throws -> DocumentImportResult {
        try await request("import_document", params: DocumentImportParameters(path: path))
    }

    public func status() async throws -> EngineStatus {
        try await request("status", params: EmptyParameters())
    }

    public func rewrite(text: String, mode: String, modelPath: String? = nil, runtimePath: String? = nil) async throws -> RewriteResult {
        let result: RewriteResult = try await request(
            "rewrite", params: RewriteParameters(text: text, mode: mode, modelPath: modelPath, runtimePath: runtimePath)
        )
        guard result.local else { throw EngineClientError.invalidResponse("La reformulation doit être locale.") }
        return result
    }

    public func semanticReview(text: String, modelPath: String? = nil, runtimePath: String? = nil) async throws -> SemanticReviewResult {
        let result: SemanticReviewResult = try await request("review", params: ReviewParameters(text: text, modelPath: modelPath, runtimePath: runtimePath))
        guard result.local else { throw EngineClientError.invalidResponse("La revue du sens doit être locale.") }
        do { try result.validateEvidence(in: text) }
        catch { throw EngineClientError.invalidResponse(error.localizedDescription) }
        return result
    }

    public func shutdown() async {
        isShutdown = true
        disconnect(error: EngineClientError.shutDown)
        let retiring = Array(retiringTransports.values)
        await withTaskGroup(of: Void.self) { group in
            for connection in retiring { group.addTask { await connection.waitForExit() } }
        }
    }

    private func request<Parameters: Encodable & Sendable, Result: Decodable & Sendable>(
        _ operation: String, params: Parameters, timeout: TimeInterval? = nil
    ) async throws -> Result {
        guard !isShutdown else { throw EngineClientError.shutDown }
        try Task.checkCancellation()
        let seconds = timeout ?? requestTimeout
        guard seconds.isFinite, seconds > 0, seconds <= 86_400 else { throw EngineClientError.transport("Délai de requête invalide.") }
        let id = UUID().uuidString
        let data = try JSONEncoder().encode(RequestEnvelope(id: id, op: operation, params: params))
        // EngineTransport appends one newline to this UTF-8 JSON frame.
        guard data.count < 2_000_000 else {
            throw EngineClientError.remote(code: "REQUEST_TOO_LARGE", message: "Cette requête dépasse la taille du protocole local. Réduisez le texte ou les critères envoyés au moteur.")
        }
        try ensureConnection()
        let response: Data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self, seconds] in
                    do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
                    catch { return }
                    await self?.timedOut(id: id, seconds: seconds)
                }
                queue.append(PendingRequest(id: id, data: data, continuation: continuation, timeout: timeout))
                sendNext()
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
        do {
            return try JSONDecoder().decode(ResultEnvelope<Result>.self, from: response).result
        } catch {
            throw EngineClientError.invalidResponse(String(describing: error))
        }
    }

    private func ensureConnection() throws {
        // A cancelled worker may still be unwinding and reaping a syntax/LLM
        // child. Queue new requests until it exits to avoid overlapping models.
        guard transport == nil, retiringTransports.isEmpty else { return }
        guard pythonURL.isFileURL, scriptURL.isFileURL, dataDirectory.isFileURL else {
            throw EngineClientError.launchFailed("Les chemins du moteur doivent être locaux.")
        }
        let connection = try EngineTransport(
            pythonURL: pythonURL, scriptURL: scriptURL, dataDirectory: dataDirectory,
            maximumResponseBytes: maximumResponseBytes
        )
        let token = UUID()
        generation = token
        transport = connection
        readerTask = Task { [weak self, connection] in
            do {
                for try await line in connection.lines {
                    guard let self else { connection.stop(); return }
                    await self.receive(line, generation: token)
                }
                await self?.connectionEnded(generation: token, error: nil)
            } catch {
                await self?.connectionEnded(generation: token, error: error)
            }
        }
    }

    private func sendNext() {
        guard active == nil, !queue.isEmpty, let transport else { return }
        let next = queue.removeFirst()
        active = next
        transport.write(next.data)
    }

    private func receive(_ data: Data, generation token: UUID) {
        guard generation == token else { return }
        guard let current = active else {
            disconnect(error: EngineClientError.invalidResponse("Réponse reçue sans requête active."))
            return
        }
        do {
            let header = try JSONDecoder().decode(ResponseHeader.self, from: data)
            guard header.id == current.id else {
                disconnect(error: EngineClientError.mismatchedResponseID(expected: current.id, received: header.id))
                return
            }
            guard header.hasResult != header.hasError else {
                throw EngineClientError.invalidResponse("Un seul champ result ou error est requis.")
            }
            current.timeout.cancel()
            active = nil
            if let error = header.error {
                current.continuation.resume(throwing: EngineClientError.remote(code: error.code, message: error.message))
            } else {
                current.continuation.resume(returning: data)
            }
            sendNext()
        } catch {
            disconnect(error: (error as? EngineClientError) ?? .invalidResponse(String(describing: error)))
        }
    }

    private func connectionEnded(generation token: UUID, error: Error?) {
        guard generation == token else { return }
        disconnect(error: error ?? EngineClientError.unexpectedEOF(stderr: transport?.stderrTail ?? ""))
    }

    private func timedOut(id: String, seconds: TimeInterval) {
        let error = EngineClientError.timeout(seconds: seconds)
        if active?.id == id {
            disconnect(error: error)
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            let pending = queue.remove(at: index)
            pending.timeout.cancel()
            pending.continuation.resume(throwing: error)
        }
    }

    private func cancel(id: String) {
        if active?.id == id {
            // Discard the connection so its late response cannot satisfy the next request.
            // Unsent requests belong to other callers and remain safe to send
            // on a fresh process; cancellation affects only its own request.
            disconnect(error: CancellationError(), keepingQueued: true)
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            let pending = queue.remove(at: index)
            pending.timeout.cancel()
            pending.continuation.resume(throwing: CancellationError())
        }
    }

    private func disconnect(error: Error, keepingQueued: Bool = false) {
        generation = nil
        readerTask?.cancel()
        readerTask = nil
        if let connection = transport {
            connection.stop()
            let retiredID = UUID()
            retiringTransports[retiredID] = connection
            Task { [weak self, connection] in
                await connection.waitForExit()
                await self?.forgetRetiredTransport(retiredID)
            }
        }
        transport = nil
        var pending: [PendingRequest] = []
        if !keepingQueued {
            pending = queue
            queue.removeAll()
        }
        if let active { pending.insert(active, at: 0) }
        active = nil
        for request in pending {
            request.timeout.cancel()
            request.continuation.resume(throwing: error)
        }
        if keepingQueued, !queue.isEmpty {
            do {
                try ensureConnection()
                sendNext()
            } catch {
                disconnect(error: error)
            }
        }
    }

    private func forgetRetiredTransport(_ id: UUID) {
        retiringTransports.removeValue(forKey: id)
        guard !isShutdown, retiringTransports.isEmpty, !queue.isEmpty else { return }
        do {
            try ensureConnection()
            sendNext()
        } catch { disconnect(error: error) }
    }
}

private struct PendingRequest {
    let id: String
    let data: Data
    let continuation: CheckedContinuation<Data, Error>
    let timeout: Task<Void, Never>
}

private struct RequestEnvelope<Parameters: Encodable>: Encodable {
    let id: String
    let op: String
    let params: Parameters
}

private struct ResultEnvelope<Result: Decodable>: Decodable { let result: Result }
private struct RemoteError: Decodable { let code: String; let message: String }

private struct ResponseHeader: Decodable {
    let id: String?
    let hasResult: Bool
    let hasError: Bool
    let error: RemoteError?

    private enum CodingKeys: String, CodingKey { case id, result, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        hasResult = container.contains(.result)
        hasError = container.contains(.error)
        error = hasError ? try container.decode(RemoteError.self, forKey: .error) : nil
    }
}

private struct EmptyParameters: Encodable, Sendable {}
private struct AnalyzeParameters: Encodable, Sendable { let text: String; let options: AnalysisOptions }
private struct LexicalDetailsParameters: Encodable, Sendable { let word: String; let entryID: String?; let limit: Int }
private struct WordParameters: Encodable, Sendable { let word: String }
private struct SearchParameters: Encodable, Sendable { let query: String; let limit: Int; let mode: String }
private struct VerbParameters: Encodable, Sendable { let verb: String }
private struct GuideParameters: Encodable, Sendable { let query: String? }
private struct RewriteParameters: Encodable, Sendable { let text: String; let mode: String; let modelPath: String?; let runtimePath: String? }

private struct DocumentImportParameters: Encodable, Sendable { let path: String }
private struct ReviewParameters: Encodable, Sendable { let text: String; let modelPath: String?; let runtimePath: String? }
private struct SyntaxParameters: Encodable, Sendable { let text: String; let profile: String }
private struct DocumentExportParameters: Encodable, Sendable {
    let path: String
    let text: String
    let formatting: DocumentFormatting?
}
