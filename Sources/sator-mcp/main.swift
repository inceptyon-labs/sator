// sator-mcp: the MCP server AI clients start. It relays stdio to the Sator app it ships in,
// which serves the tools on a Unix socket, and starts that app when it isn't running.

import Darwin
import Foundation

let socketPath = URL.applicationSupportDirectory.appending(path: "Sator/mcp.sock").path

func connectToSator() -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
        close(fd)
        return nil
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
        close(fd)
        return nil
    }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    return fd
}

/// The app this helper is inside: Sator.app/Contents/MacOS/sator-mcp, maybe through a symlink.
func enclosingApp() -> URL? {
    let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

/// Copies bytes until either end closes.
func pump(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count <= 0 { return }
        var offset = 0
        while offset < count {
            let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, count - offset) }
            if written <= 0 { return }
            offset += written
        }
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sator-mcp: \(message)\n".utf8))
    exit(1)
}

func run() -> Never {
    signal(SIGPIPE, SIG_IGN)
    var connection = connectToSator()
    if connection == nil {
        guard let app = enclosingApp() else { fail("Sator isn't running. Open Sator, then try again.") }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", app.path]
        do {
            try open.run()
        } catch {
            fail("Sator isn't running and couldn't be opened: \(error.localizedDescription)")
        }
        for _ in 0..<75 where connection == nil {
            usleep(200_000)
            connection = connectToSator()
        }
    }
    guard let fd = connection else { fail("Sator didn't start listening. Open Sator, then try again.") }
    let toSator = Thread {
        pump(from: STDIN_FILENO, to: fd)
        shutdown(fd, SHUT_WR)
    }
    toSator.start()
    pump(from: fd, to: STDOUT_FILENO)
    exit(0)
}

run()
