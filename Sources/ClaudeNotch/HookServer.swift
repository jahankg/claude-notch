import Foundation

/// Listens on ~/.claude-notch/notch.sock for events from the `notch-hook` helper.
///
/// Each connection carries one JSON line. For PermissionRequest the helper keeps
/// the connection open and waits for our answer line ({"behavior":"allow"|"deny"});
/// closing without answering hands the decision back to Claude Code's own prompt.
final class HookServer {
    struct Message {
        let host: String
        let termProgram: String
        let event: [String: Any]
        /// Present only for PermissionRequest: the line back to the waiting helper.
        let connection: Connection?
    }

    /// An open connection from a helper that's waiting for a permission answer.
    final class Connection {
        private let fd: Int32
        private let lock = NSLock()
        private var closed = false
        private var eofWatch: DispatchSourceRead?
        /// Called (on the main queue) if the helper gives up first, e.g. its wait ran out.
        var onClosed: (() -> Void)?

        init(fd: Int32, queue: DispatchQueue) {
            self.fd = fd
            let watch = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            watch.setEventHandler { [weak self] in
                guard let self else { return }
                var byte: UInt8 = 0
                if recv(fd, &byte, 1, MSG_PEEK) <= 0 {
                    self.finish()
                    let cb = self.onClosed
                    DispatchQueue.main.async { cb?() }
                }
            }
            // The fd is closed only after the source lets go of it (libdispatch requires this).
            watch.setCancelHandler { close(fd) }
            eofWatch = watch
            watch.resume()
        }

        func reply(allow: Bool) {
            lock.lock(); defer { lock.unlock() }
            guard !closed else { return }
            let line = allow ? "{\"behavior\":\"allow\"}\n" : "{\"behavior\":\"deny\"}\n"
            _ = line.withCString { write(fd, $0, strlen($0)) }
            closeLocked()
        }

        /// Close without answering: Claude Code falls back to its normal prompt.
        func finish() {
            lock.lock(); defer { lock.unlock() }
            closeLocked()
        }

        private func closeLocked() {
            guard !closed else { return }
            closed = true
            eofWatch?.cancel() // its cancel handler closes the fd
        }

        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return !closed }
    }

    static var directory: String { NSHomeDirectory() + "/.claude-notch" }
    static var socketPath: String { directory + "/notch.sock" }

    var onMessage: (Message) -> Void = { _ in }

    private let queue = DispatchQueue(label: "claude-notch.hook-server")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    func start() throws {
        try FileManager.default.createDirectory(atPath: Self.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(Self.socketPath) // leftover from a previous run

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(Self.socketPath.utf8)
        // sun_path holds 104 bytes including the terminator; a very long home path won't fit.
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw POSIXError(.EIO) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in for (i, b) in bytes.enumerated() { buf[i] = b } }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(listenFD, 16) == 0 else {
            close(listenFD)
            listenFD = -1
            throw POSIXError(.EADDRINUSE)
        }
        chmod(Self.socketPath, 0o600) // only you can talk to the notch

        let fd = listenFD
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    func stop() {
        acceptSource?.cancel() // closes the listening socket
        acceptSource = nil
        listenFD = -1
        unlink(Self.socketPath)
    }

    private func acceptOne() {
        let client = accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // Read the single request line.
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !data.contains(0x0A), data.count < 4_000_000 {
            let n = read(client, &chunk, chunk.count)
            if n <= 0 { break }
            data.append(contentsOf: chunk[0..<n])
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data.prefix { $0 != 0x0A })) as? [String: Any],
              let event = obj["event"] as? [String: Any] else { close(client); return }

        let isPermission = event["hook_event_name"] as? String == "PermissionRequest"
        let connection = isPermission ? Connection(fd: client, queue: queue) : nil
        if !isPermission { close(client) }
        let message = Message(host: obj["host"] as? String ?? "CLI",
                              termProgram: obj["term_program"] as? String ?? "",
                              event: event, connection: connection)
        DispatchQueue.main.async { [weak self] in self?.onMessage(message) }
    }
}
