import Darwin
import Foundation

struct HexSubscription: Sendable {
    let events: AsyncThrowingStream<String, Error>
    let cancel: @Sendable () -> Void
}

private enum HexTransportError: Error {
    case invalidDiscovery, subscriptionRefused, invalidEvent, invalidMeetingID, invalidRange, commandFailed
}

struct HexLocalTransport: Sendable {
    var executableURL = URL(filePath: "/Applications/Hex.app/Contents/MacOS/hex")
    var discoveryFile = URL.applicationSupportDirectory.appending(path: "hex/local-api.json")

    func subscribe() async throws -> HexSubscription {
        try Task.checkCancellation()
        let request = try Self.subscriptionRequest(discoveryFile: discoveryFile)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
        ]
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        return try await Self.subscribe(request: request, session: session)
    }

    static func subscribe(request: URLRequest, session: URLSession) async throws -> HexSubscription {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.mimeType == "text/event-stream" else { throw HexTransportError.subscriptionRefused }
            try Task.checkCancellation()
            let (events, continuation) = AsyncThrowingStream<String, Error>.makeStream(
                bufferingPolicy: .bufferingOldest(256))
            let reader = Task {
                defer { session.invalidateAndCancel() }
                do {
                    var line = Data()
                    for try await byte in bytes {
                        if byte == 10 {
                            if let id = try Self.finishedMeetingID(line: line),
                               case .dropped = continuation.yield(id) {
                                // Reconnect and list from the cursor rather than silently losing a hint.
                                throw HexTransportError.invalidEvent
                            }
                            line.removeAll(keepingCapacity: true)
                        } else {
                            guard line.count < 4096 else { throw HexTransportError.invalidEvent }
                            line.append(byte)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: HexTransportError.subscriptionRefused)
                }
            }
            let cancel: @Sendable () -> Void = {
                session.invalidateAndCancel()
                reader.cancel()
            }
            continuation.onTermination = { _ in cancel() }
            return HexSubscription(events: events, cancel: cancel)
        } catch {
            session.invalidateAndCancel()
            try Task.checkCancellation()
            throw HexTransportError.subscriptionRefused
        }
    }

    static func subscriptionRequest(discoveryFile: URL) throws -> URLRequest {
        struct Discovery: Decodable {
            let port: UInt16
            let token: String
            let apiVersion: String
            let pid: Int32
        }
        let fd = open(discoveryFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw HexTransportError.invalidDiscovery }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              let data = try? file.read(upToCount: 4097), data.count <= 4096,
              let document = try? JSONDecoder().decode(Discovery.self, from: data),
              document.apiVersion == "2", document.port != 0,
              document.pid > 0, kill(document.pid, 0) == 0,
              document.token.wholeMatch(of: /hex_[0-9a-f]{64}/) != nil,
              let url = URL(string: "http://127.0.0.1:\(document.port)/meetings/events")
        else { throw HexTransportError.invalidDiscovery }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(document.token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    static func finishedMeetingID(line: Data) throws -> String? {
        struct Event: Decodable {
            let type: String
            let id: String?
        }
        guard line.starts(with: "data:".utf8) else { return nil }
        guard let event = try? JSONDecoder().decode(Event.self, from: line.dropFirst(5)) else {
            throw HexTransportError.invalidEvent
        }
        guard event.type == "meeting.finished" else { return nil }
        guard let id = event.id, isMeetingID(id) else { throw HexTransportError.invalidMeetingID }
        return id
    }

    private static func isMeetingID(_ id: String) -> Bool {
        // Both recording and file import in Hex 3.6.1 use "{created_at_ms}-{pid}".
        guard let parts = id.wholeMatch(of: /(0|[1-9][0-9]{0,19})-([1-9][0-9]{0,9})/) else { return false }
        return UInt64(parts.1) != nil && UInt32(parts.2) != nil
    }

    func list(since: Int64, until: Int64?) async throws -> Data {
        guard since >= 0, until.map({ $0 > since }) ?? true else { throw HexTransportError.invalidRange }
        // Hex reads ten digits as seconds and fewer than ten as a date expression.
        func milliseconds(_ value: Int64) -> String { String(format: "%011lld", value) }
        var args = ["meetings", "list", "--since", milliseconds(since), "--limit", "200", "--json"]
        if let until { args += ["--until", milliseconds(until)] }
        return try await run(args)
    }

    func show(id: String) async throws -> Data {
        struct Show: Decodable {
            struct Meeting: Decodable { let id: String }
            let meeting: Meeting
        }
        guard Self.isMeetingID(id) else { throw HexTransportError.invalidMeetingID }
        let data = try await run(["meetings", "show", id, "--json"])
        // Even a numeric ID can be a prefix of another meeting's ID after retention removes it.
        guard (try? JSONDecoder().decode(Show.self, from: data))?.meeting.id == id else {
            throw HexTransportError.invalidMeetingID
        }
        return data
    }

    private func run(_ args: [String]) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executableURL
        process.arguments = args
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let (exitStatus, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { task in
            exitContinuation.yield(task.terminationStatus)
            exitContinuation.finish()
        }
        do { try process.run() } catch { throw HexTransportError.commandFailed }
        return try await withTaskCancellationHandler {
            let result: Result<Data, HexTransportError> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let data = try output.fileHandleForReading.readToEnd() ?? Data()
                        continuation.resume(returning: .success(data))
                    } catch {
                        if process.isRunning { process.terminate() }
                        continuation.resume(returning: .failure(.commandFailed))
                    }
                }
            }
            var iterator = exitStatus.makeAsyncIterator()
            let status = await iterator.next()
            try Task.checkCancellation()
            guard status == 0 else { throw HexTransportError.commandFailed }
            return try result.get()
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
