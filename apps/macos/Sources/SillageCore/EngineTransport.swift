import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Darwin delivers a write-induced SIGPIPE to any thread of the process that
/// does not block it, so the per-thread mask in `writeWithoutSIGPIPE` cannot
/// protect the writer on its own. Ignoring the signal process-wide makes the
/// write report EPIPE, which the transport turns into a typed error.
private let ignoreProcessSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

/// All mutable shared state is guarded by lock. Each descriptor has one IO
/// queue, which owns closing it; stop never closes an fd underneath a read/write.
internal final class EngineTransport: @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let errors: FileHandle
    private let maximumResponseBytes: Int
    private let writer = DispatchQueue(label: "fr.sillage.engine.stdin", qos: .userInitiated)
    private let lock = NSLock()
    private var stopped = false
    private var errorTail = Data()
    private var exitWaitTask: Task<Void, Never>?

    init(pythonURL: URL, scriptURL: URL, dataDirectory: URL, maximumResponseBytes: Int) throws {
        var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation!
        lines = AsyncThrowingStream(bufferingPolicy: .bufferingOldest(64)) { streamContinuation = $0 }
        continuation = streamContinuation
        self.maximumResponseBytes = maximumResponseBytes
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors = stderr.fileHandleForReading
        process = Process()
        process.executableURL = pythonURL
        process.arguments = ["-u", scriptURL.path, "--stdio", "--data-dir", dataDirectory.path]
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONIOENCODING"] = "utf-8"
        process.environment = environment
        process.standardInput = stdin.fileHandleForReading
        process.standardOutput = stdout.fileHandleForWriting
        process.standardError = stderr.fileHandleForWriting
        do {
            for handle in [input, output, errors] {
                let flags = fcntl(handle.fileDescriptor, F_GETFL)
                guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                    throw ioError("Configuration des pipes", errno)
                }
            }
            _ = ignoreProcessSIGPIPE
            try process.run()
        } catch {
            for handle in [input, output, errors, stdin.fileHandleForReading,
                           stdout.fileHandleForWriting, stderr.fileHandleForWriting] {
                try? handle.close()
            }
            throw EngineClientError.launchFailed(String(describing: error))
        }
        // Retaining these ends in the parent would prevent EOF/EPIPE detection.
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        DispatchQueue(label: "fr.sillage.engine.stdout", qos: .userInitiated).async { [self] in readOutput() }
        DispatchQueue(label: "fr.sillage.engine.stderr", qos: .utility).async { [self] in readErrors() }
    }

    var stderrTail: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: errorTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func write(_ data: Data) {
        writer.async { [self] in
            guard !isStopped else { return }
            var framed = data
            framed.append(0x0A)
            do {
                try writeWithoutSIGPIPE(framed)
            } catch {
                fail(error)
            }
        }
    }

    func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        lock.unlock()
        continuation.finish()
        writer.async { [input] in try? input.close() }
        if process.isRunning {
            // Give Python a chance to run finally blocks and stop its local
            // llama-server process before enforcing a bounded hard stop. The
            // continuation is already finished, so this never blocks the UI.
            _ = kill(process.processIdentifier, SIGTERM)
            let worker = process
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if worker.isRunning { _ = kill(worker.processIdentifier, SIGKILL) }
            }
        }
    }

    /// Wait off the caller's executor until the worker has reaped its child and
    /// exited, or the bounded fallback in stop() has terminated it.
    func waitForExit() async {
        await exitWaiter().value
    }

    private func exitWaiter() -> Task<Void, Never> {
        lock.lock()
        defer { lock.unlock() }
        if let exitWaitTask { return exitWaitTask }
        // Foundation's waitUntilExit() drives a run loop on the calling thread
        // and can wait forever for a child its own monitor already reaped, which
        // a shutdown would then never outlive. The published state has no such
        // dependency, and stop() bounds the wait with a hard kill.
        let waiter = Task.detached(priority: .utility) { [process] in
            while process.isRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        exitWaitTask = waiter
        return waiter
    }

    private func fail(_ error: Error) {
        continuation.finish(throwing: error)
        stop()
    }

    private func readOutput() {
        defer { try? output.close() }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while !isStopped {
            let count = chunk.withUnsafeMutableBytes { raw in
                systemRead(output.fileDescriptor, raw.baseAddress!, raw.count)
            }
            if count > 0 {
                // Search only the new chunk. Rescanning the accumulated frame
                // for every read makes a large JSON response quadratic.
                var start = 0
                while let newline = chunk[start..<count].firstIndex(of: 0x0A) {
                    guard newline - start <= maximumResponseBytes - buffer.count else {
                        fail(EngineClientError.invalidResponse("La réponse dépasse la taille maximale."))
                        return
                    }
                    buffer.append(contentsOf: chunk[start..<newline])
                    guard emit(buffer) else { return }
                    buffer = Data()
                    start = newline + 1
                }
                guard count - start <= maximumResponseBytes - buffer.count else {
                    fail(EngineClientError.invalidResponse("La réponse dépasse la taille maximale."))
                    return
                }
                buffer.append(contentsOf: chunk[start..<count])
            } else if count == 0 {
                // Accept a final complete JSON frame even without a final LF.
                if !buffer.isEmpty, !emit(buffer) { return }
                continuation.finish()
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                if !waitFor(output.fileDescriptor, events: Int16(POLLIN)) { return }
            } else {
                fail(ioError("Lecture stdout", errno))
                return
            }
        }
    }

    private func emit(_ line: Data) -> Bool {
        guard line.count <= maximumResponseBytes else {
            fail(EngineClientError.invalidResponse("La réponse dépasse la taille maximale."))
            return false
        }
        switch continuation.yield(line) {
        case .enqueued: return true
        case .dropped:
            fail(EngineClientError.invalidResponse("Trop de réponses sans requête correspondante."))
            return false
        case .terminated: return false
        @unknown default: return false
        }
    }

    private func readErrors() {
        defer { try? errors.close() }
        var chunk = [UInt8](repeating: 0, count: 8_192)
        while !isStopped {
            let count = chunk.withUnsafeMutableBytes { raw in
                systemRead(errors.fileDescriptor, raw.baseAddress!, raw.count)
            }
            if count > 0 {
                lock.lock()
                errorTail.append(contentsOf: chunk.prefix(count))
                if errorTail.count > 8_192 { errorTail = Data(errorTail.suffix(8_192)) }
                lock.unlock()
            } else if count == 0 {
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                if !waitFor(errors.fileDescriptor, events: Int16(POLLIN)) { return }
            } else {
                // stderr is diagnostic; a read error must not corrupt JSONL.
                return
            }
        }
    }

    /// Nonblocking writes plus finite poll intervals let timeout/shutdown stop a
    /// writer even when a hung child never reads stdin. SIGPIPE is blocked only
    /// on this IO thread, avoiding a process-wide signal disposition change.
    private func writeWithoutSIGPIPE(_ data: Data) throws {
        var blocked = sigset_t()
        var previous = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGPIPE)
        let maskError = pthread_sigmask(SIG_BLOCK, &blocked, &previous)
        guard maskError == 0 else { throw ioError("Masquage SIGPIPE", maskError) }
        var pendingBefore = sigset_t()
        sigpending(&pendingBefore)
        let wasPending = sigismember(&pendingBefore, SIGPIPE) == 1
        defer {
            var pendingAfter = sigset_t()
            sigpending(&pendingAfter)
            if !wasPending && sigismember(&pendingAfter, SIGPIPE) == 1 {
                var signal: Int32 = 0
                sigwait(&blocked, &signal)
            }
            pthread_sigmask(SIG_SETMASK, &previous, nil)
        }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count && !isStopped {
                let count = systemWrite(input.fileDescriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    if !waitFor(input.fileDescriptor, events: Int16(POLLOUT)) { return }
                } else {
                    throw ioError("Écriture stdin", count == 0 ? EPIPE : errno)
                }
            }
        }
    }

    private func waitFor(_ fd: Int32, events: Int16) -> Bool {
        while !isStopped {
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, 100)
            if result > 0 { return true } // HUP/ERR are handled by the next read/write.
            if result < 0 && errno != EINTR {
                fail(ioError("Attente d’un pipe", errno))
                return false
            }
        }
        return false
    }
}

private func ioError(_ operation: String, _ code: Int32) -> EngineClientError {
    .transport("\(operation) : \(String(cString: strerror(code)))")
}

private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.read(fd, buffer, count)
    #else
    return Glibc.read(fd, buffer, count)
    #endif
}

private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.write(fd, buffer, count)
    #else
    return Glibc.write(fd, buffer, count)
    #endif
}
