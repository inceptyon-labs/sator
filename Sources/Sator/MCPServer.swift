import Darwin
import Foundation
import Observation
import OSLog

private let log = Logger(subsystem: "com.inceptyon.sator", category: "mcp")

/// Serves MCP to AI clients on this Mac. A client starts `sator-mcp`, which relays its stdio to
/// a Unix socket here, one JSON-RPC message per line. The socket is only the user's to open, and
/// the tools work only while Settings allows AI clients.
@MainActor
@Observable
final class MCPServer {
    static let enabledKey = "allowsAIClients"
    static let socketURL = URL.applicationSupportDirectory.appending(path: "Sator/mcp.sock")
    /// The MCP versions this speaks; the tools use nothing a later one changed.
    private static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    /// Held by the copy of Sator that answers on the socket. The system lets go of it when that
    /// copy quits or crashes.
    static let lockURL = URL.applicationSupportDirectory.appending(path: "Sator/mcp.lock")

    /// This copy of Sator answers on the socket. Another copy that runs at the same time, such
    /// as a development build, waits until the first one quits.
    private(set) var isServing = false
    /// Another copy holds the lock, so this one waits.
    private(set) var otherCopyAnswers = false
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var lock: Int32 = -1
    @ObservationIgnored private var listener: Int32 = -1
    @ObservationIgnored private var acceptSource: DispatchSourceRead?
    @ObservationIgnored private var connections: [Int32: Connection] = [:]
    @ObservationIgnored private var waitTimer: Timer?

    init(model: AppModel) {
        self.model = model
    }

    /// Listens on the socket, or waits for the copy of Sator that does to quit.
    func start() {
        guard !takeOver() else { return }
        if otherCopyAnswers { log.notice("another copy of Sator answers AI clients") }
        waitTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.takeOver() else { return }
                self.waitTimer?.invalidate()
                self.waitTimer = nil
            }
        }
    }

    /// Takes the lock and listens; false while another copy holds it.
    private func takeOver() -> Bool {
        try? FileManager.default.createDirectory(at: Self.socketURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if lock < 0 { lock = open(Self.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600) }
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            otherCopyAnswers = lock >= 0 && errno == EWOULDBLOCK
            return false
        }
        otherCopyAnswers = false
        guard listen() else {
            // Let go, so this copy or another tries again.
            flock(lock, LOCK_UN)
            return false
        }
        return true
    }

    /// Removes the socket as this copy quits; the lock goes with the process.
    func stop() {
        guard isServing else { return }
        acceptSource?.cancel()
        acceptSource = nil
        isServing = false
        unlink(Self.socketURL.path)
    }

    private func listen() -> Bool {
        let path = Self.socketURL.path
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            log.error("socket failed: \(errno)")
            return false
        }
        guard var address = Self.address(path) else {
            log.error("the socket path is too long: \(path, privacy: .public)")
            close(fd)
            return false
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else {
            log.error("listening on \(path, privacy: .public) failed: \(errno)")
            close(fd)
            return false
        }
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.accept() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
        isServing = true
        log.notice("listening for AI clients")
        return true
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        // A client that went away mid-reply mustn't take the app down with SIGPIPE.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connection = Connection(fd: fd)
        connection.onLine = { [weak self, weak connection] line in
            guard let self, let connection else { return }
            self.received(line, on: connection)
        }
        connection.onClose = { [weak self] in self?.connections[fd] = nil }
        connections[fd] = connection
        connection.start()
        log.notice("an AI client connected")
    }

    private func received(_ line: Data, on connection: Connection) {
        guard let message = try? JSONDecoder().decode(JSON.self, from: line) else {
            connection.send(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]])
            return
        }
        // MCP 2025-03-26 lets a client send several messages as one array, answered as one array.
        if let batch = message.array {
            guard !batch.isEmpty else {
                connection.send(["jsonrpc": "2.0", "id": .null, "error": ["code": -32600, "message": "Empty batch"]])
                return
            }
            Task {
                var replies: [JSON] = []
                for message in batch {
                    if let reply = await reply(to: message) { replies.append(reply) }
                }
                if !replies.isEmpty { connection.send(.array(replies)) }
            }
            return
        }
        Task {
            if let reply = await reply(to: message) { connection.send(reply) }
        }
    }

    private func reply(to message: JSON) async -> JSON? {
        // Responses and notifications need no reply.
        guard let method = message["method"]?.string, let id = message["id"] else { return nil }
        let params = message["params"] ?? [:]
        do {
            return ["jsonrpc": "2.0", "id": id, "result": try await handle(method, params: params)]
        } catch let error as RPCError {
            return ["jsonrpc": "2.0", "id": id, "error": ["code": .int(error.code), "message": .string(error.message)]]
        } catch {
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": .string("\(error)")]]
        }
    }

    private func handle(_ method: String, params: JSON) async throws -> JSON {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string
            let version = asked.flatMap { Self.versions.contains($0) ? $0 : nil } ?? Self.versions.last!
            let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            return ["protocolVersion": .string(version),
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "sator", "version": .string(appVersion)],
                    "instructions": .string(MCPTools.instructions)]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": .array(MCPTools.all.map(\.definition))]
        case "tools/call":
            guard let name = params["name"]?.string, let tool = MCPTools.all.first(where: { $0.name == name }) else {
                throw RPCError(code: -32602, message: "Unknown tool: \(params["name"]?.string ?? "none given")")
            }
            guard let model else { throw RPCError(code: -32603, message: "Sator is quitting.") }
            let turnedOff = ToolResult.error("AI clients are turned off in Sator. Ask the user to turn on Settings ▸ Allow AI clients in Sator, then try again.").json
            guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return turnedOff }
            log.notice("tool \(name, privacy: .public)")
            let result: JSON
            do {
                result = try await tool.run(model, params["arguments"] ?? [:]).json
            } catch let error as ToolError {
                result = ToolResult.error(error.message).json
            }
            // The user may have turned clients off while the tool worked; what it found stays here.
            return UserDefaults.standard.bool(forKey: Self.enabledKey) ? result : turnedOff
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }
}

private struct RPCError: Error {
    let code: Int
    let message: String
}

/// One client's socket: lines in, lines out. Writes go on their own queue, so a client that
/// stops reading can't stall the app.
@MainActor
private final class Connection {
    let fd: Int32
    var onLine: ((Data) -> Void)?
    var onClose: (() -> Void)?
    private var source: DispatchSourceRead?
    private var buffer = Data()
    /// Requests are small; a client sending more than this without a line break is broken.
    private static let maxLine = 1 << 20
    private let writer = DispatchQueue(label: "com.inceptyon.sator.mcp.write")

    init(fd: Int32) {
        self.fd = fd
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable() }
        }
        source.setCancelHandler { [fd, writer] in
            writer.async { close(fd) }
        }
        source.resume()
        self.source = source
    }

    func send(_ message: JSON) {
        guard source != nil else { return }
        var line = message.data
        line.append(0x0A)
        let data = line
        writer.async { [fd] in
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if written <= 0 { return }
                    offset += written
                }
            }
        }
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let count = read(fd, &chunk, chunk.count)
        guard count > 0 else { return finish() }
        buffer.append(contentsOf: chunk[..<count])
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { onLine?(line) }
        }
        if buffer.count > Self.maxLine {
            log.error("an AI client sent over 1 MB without a line break, so Sator closed it")
            finish()
        }
    }

    private func finish() {
        source?.cancel()
        source = nil
        buffer = Data()
        onClose?()
    }
}
