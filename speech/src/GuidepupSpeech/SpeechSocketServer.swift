import Darwin
import Foundation

final class SpeechSocketServer {
    private struct OutputEvent: Encodable {
        let type: String
        let text: String?
    }

    private let queue = DispatchQueue(
        label: "dev.guidepup.speech.server",
        qos: .userInteractive
    )

    private let socketPath: String
    private var serverFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var signalSources: [DispatchSourceSignal] = []
    private var parentSource: DispatchSourceProcess?
    private var isShuttingDown = false

    init() throws {
        guard
            let groupID = Bundle.main.object(
                forInfoDictionaryKey: "GuidepupAppGroup"
            ) as? String,
            !groupID.isEmpty,
            let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: groupID
            )
        else {
            throw Self.posixError(ENOENT)
        }

        try FileManager.default.createDirectory(
            at: groupURL,
            withIntermediateDirectories: true
        )

        self.socketPath = groupURL.appendingPathComponent("s.sock").path
    }

    func start() throws {
        Darwin.signal(SIGPIPE, SIG_IGN)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)

        guard fd >= 0 else {
            throw Self.posixError()
        }

        var didStart = false
        var didBind = false

        defer {
            if !didStart {
                if didBind {
                    Darwin.unlink(socketPath)
                }
                Darwin.close(fd)
            }
        }

        let flags = fcntl(fd, F_GETFL, 0)

        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw Self.posixError()
        }

        Darwin.unlink(socketPath)

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = socketPath.utf8CString

        try withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            guard pathBytes.count <= bytes.count else {
                throw Self.posixError(ENAMETOOLONG)
            }

            for (index, byte) in pathBytes.enumerated() {
                bytes[index] = UInt8(bitPattern: byte)
            }
        }

        let addressLength = socklen_t(MemoryLayout.size(ofValue: address))

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, addressLength)
            }
        }

        guard bindResult == 0 else {
            throw Self.posixError()
        }

        didBind = true
        Darwin.chmod(socketPath, 0o600)

        guard Darwin.listen(fd, 128) == 0 else {
            throw Self.posixError()
        }

        guard Self.emit(OutputEvent(type: "ready", text: nil)) else {
            Darwin.unlink(socketPath)
            Darwin.close(fd)
            exit(EXIT_SUCCESS)
        }

        didStart = true

        queue.sync {
            self.serverFD = fd
            self.installLifecycleHandlers()
            self.installAcceptSource(fd: fd)
        }
    }

    private func installAcceptSource(fd: Int32) {
        let source = DispatchSource.makeReadSource(
            fileDescriptor: fd,
            queue: queue
        )

        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }

        source.resume()

        self.readSource = source
    }

    private func installLifecycleHandlers() {
        for sig in [SIGINT, SIGTERM] {
            Darwin.signal(sig, SIG_IGN)

            let source = DispatchSource.makeSignalSource(
                signal: sig,
                queue: queue
            )

            source.setEventHandler { [weak self] in
                self?.shutdown(exitCode: EXIT_SUCCESS)
            }

            source.resume()
            signalSources.append(source)
        }

        let parentPID = getppid()

        if parentPID > 1 {
            let source = DispatchSource.makeProcessSource(
                identifier: parentPID,
                eventMask: .exit,
                queue: queue
            )

            source.setEventHandler { [weak self] in
                self?.shutdown(exitCode: EXIT_SUCCESS)
            }

            source.resume()
            self.parentSource = source

            if getppid() != parentPID {
                shutdown(exitCode: EXIT_SUCCESS)
            }
        }
    }

    private func acceptPendingConnections() {
        while true {
            let clientFD = Darwin.accept(serverFD, nil, nil)

            if clientFD < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                break
            }

            handleClient(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { Darwin.close(clientFD) }

        let flags = fcntl(clientFD, F_GETFL, 0)

        if flags >= 0 {
            _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }

        var timeout = timeval(tv_sec: 1, tv_usec: 0)

        setsockopt(
            clientFD,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout.size(ofValue: timeout))
        )

        var payload = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let maxPayloadBytes = 1_048_576

        while payload.count < maxPayloadBytes {
            let bytesRead = Darwin.read(clientFD, &buffer, buffer.count)

            if bytesRead > 0 {
                payload.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return
            }
        }

        guard let raw = String(data: payload, encoding: .utf8), !raw.isEmpty
        else {
            return
        }

        let prefix = "speech:"
        let text =
            raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw

        guard !text.isEmpty else { return }

        if !Self.emit(OutputEvent(type: "speech", text: text)) {
            shutdown(exitCode: EXIT_SUCCESS)
        }
    }

    private func shutdown(exitCode: Int32) {
        guard !isShuttingDown else { return }

        isShuttingDown = true

        readSource?.cancel()
        readSource = nil

        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }

        Darwin.unlink(socketPath)

        exit(exitCode)
    }

    @discardableResult
    private static func emit(_ event: OutputEvent) -> Bool {
        guard var data = try? JSONEncoder().encode(event) else {
            return true
        }

        data.append(0x0A)

        return data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }

            var offset = 0

            while offset < rawBuffer.count {
                let written = Darwin.write(
                    STDOUT_FILENO,
                    baseAddress.advanced(by: offset),
                    rawBuffer.count - offset
                )

                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }

                guard written > 0 else {
                    return false
                }

                offset += written
            }
            return true
        }
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
