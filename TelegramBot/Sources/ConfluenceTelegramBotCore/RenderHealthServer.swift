import Foundation
#if canImport(Glibc)
import Glibc
private let SOCK_STREAM_VALUE: Int32 = Int32(SOCK_STREAM.rawValue)
#elseif canImport(Darwin)
import Darwin
private let SOCK_STREAM_VALUE: Int32 = SOCK_STREAM
#endif

/// Zero-dependency POSIX HTTP server bound to `0.0.0.0:$PORT` (default `10000`)
/// responding `200 OK` on `/` and `/health` so Render keeps the Web Service healthy
/// and external uptime pings keep the bot awake 24/7.
public final class RenderHealthServer: @unchecked Sendable {
    public let port: UInt16
    private let statusProvider: @Sendable () -> String
    private var serverFD: Int32 = -1
    private var running: Bool = false

    public init(port: UInt16, statusProvider: @escaping @Sendable () -> String) {
        self.port = port
        self.statusProvider = statusProvider
    }

    public func startInBackground() throws {
        let fd = socket(AF_INET, SOCK_STREAM_VALUE, 0)
        guard fd >= 0 else {
            throw NSError(domain: "RenderHealthServer", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            throw NSError(domain: "RenderHealthServer", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "bind(0.0.0.0:\(port)) failed (errno=\(errno))"])
        }
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw NSError(domain: "RenderHealthServer", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "listen() failed (errno=\(errno))"])
        }

        self.serverFD = fd
        self.running = true

        Thread.detachNewThread { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        running = false
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
    }

    private func acceptLoop() {
        while running && serverFD >= 0 {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(serverFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if !running { break }
                continue
            }
            handleClient(fd: clientFD)
        }
    }

    private func handleClient(fd: Int32) {
        defer { close(fd) }

        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: 1024)
        let bytesRead = read(fd, &buffer, buffer.count)
        let reqText = bytesRead > 0 ? String(decoding: buffer[0..<bytesRead], as: UTF8.self) : ""
        let firstLine = reqText.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]).uppercased() : "GET"
        let rawPath = parts.count > 1 ? String(parts[1]) : "/"
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

        let response: String
        if path == "/" || path == "/health" {
            let body = statusProvider()
            let bodyBytes = Array(body.utf8)
            if method == "HEAD" {
                response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n"
            } else {
                response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n\(body)"
            }
        } else {
            let body = #"{"status":"not_found"}"#
            response = "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }

        let outBytes = Array(response.utf8)
        outBytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var totalSent = 0
            while totalSent < buf.count {
                let sent = write(fd, base.advanced(by: totalSent), buf.count - totalSent)
                if sent <= 0 { break }
                totalSent += sent
            }
        }
    }
}
