import Foundation
import Darwin

// WP09: the local control channel of ProxiRoute.
//
// The app and a foreground CLI are controllers of the extension, and only one
// of them is a controller at a time (see InstanceLock). This file is the
// small local interface that lets a script ask who is in control, what live
// connections there are, close one of them, or ask the controller to reload
// its profile - without starting a second controller.
//
// It is a unix socket in the support folder of the app, which is owned by the
// user and has no permission for anyone else (0700). The socket itself is
// 0600, the peer must be the same user (getpeereid), and every request has to
// carry the random token of the 0600 token file next to the socket. A server
// never hands out anything it was not asked for: the responses carry the
// fields of ControlStatus and ControlFlow and nothing else, so no secret and
// no proxy address can travel through the channel.

// MARK: - protocol

// One request, one line of JSON.
struct ControlRequest: Codable, Equatable {
    var token: String? = nil
    var command: String? = nil
    var id: UInt64? = nil
}

// One live connection, as --flows lists it.
struct ControlFlow: Codable, Equatable {
    let id: UInt64
    let process: String
    let destination: String
    let port: Int
    let protocolName: String
    let proxy: String
    let bytesUp: Int64
    let bytesDown: Int64
    let age: Double
    let idle: Double
    let source: String

    enum CodingKeys: String, CodingKey {
        case id, process, destination, port, proxy, bytesUp, bytesDown, age, idle, source
        case protocolName = "protocol"
    }
}

// The state of the controller, as --status reports it.
struct ControlStatus: Codable, Equatable {
    let controller: String
    let running: Bool
    let mode: String
    let profile: String?
    let pid: Int32
    let flows: Int?
    let providerChannel: String?
}

// One answer, one line of JSON.
struct ControlResponse: Codable, Equatable {
    var ok: Bool = false
    var code: String? = nil
    var error: String? = nil
    var status: ControlStatus? = nil
    var flows: [ControlFlow]? = nil
    var killed: Bool? = nil
    var reloaded: Bool? = nil
    var message: String? = nil

    static func failure(code: String, message: String) -> ControlResponse {
        return ControlResponse(ok: false, code: code, error: message)
    }
}

// The label of a proxy, kept in memory for the safe name of the output.
// The address fields are used only to recognise the display label of a proxy
// on its way out, and are never part of a response.
struct ControlProxyLabel: Equatable {
    let id: String
    let name: String
    let type: String
    let host: String
    let port: Int
}

enum ControlChannelError: Error, Equatable {
    case noController
    case insecureChannel(String)
    case alreadyRunning
    case timeout
    case badResponse(String)
    case tooLarge
    case channelError(String)

    var code: String {
        switch self {
        case .noController: return "no_controller"
        case .insecureChannel: return "insecure_channel"
        case .alreadyRunning: return "already_running"
        case .timeout: return "timeout"
        case .badResponse: return "bad_response"
        case .tooLarge: return "too_large"
        case .channelError: return "control_error"
        }
    }

    var message: String {
        switch self {
        case .noController:
            return "No ProxiRoute controller is running. Start the ProxiRoute app or run `proxiRoute --profile <name>` first."
        case .insecureChannel(let text): return text
        case .alreadyRunning:
            return "A ProxiRoute controller is already listening on the control channel."
        case .timeout:
            return "The controller did not answer in time."
        case .badResponse(let text): return text
        case .tooLarge:
            return "The request is too large."
        case .channelError(let text): return text
        }
    }
}

// MARK: - the channel: paths, permissions, authentication and framing

enum ControlChannel {
    static let socketName = "control.sock"
    static let tokenName = "control.token"
    // A request is a short line of JSON. A line longer than this is refused
    // instead of being buffered without a limit.
    static let maxRequestBytes = 16 * 1024
    // A response can carry the whole list of live connections.
    static let maxResponseBytes = 4 * 1024 * 1024
    // How long a client waits for an answer, and how long a request or an
    // answer may take on a socket.
    static let clientTimeout: TimeInterval = 3
    static let acceptPollSeconds: TimeInterval = 0.2

    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ProxiRoute")

    static func socketURL(in directory: URL = defaultDirectory) -> URL {
        return directory.appendingPathComponent(socketName)
    }

    static func tokenURL(in directory: URL = defaultDirectory) -> URL {
        return directory.appendingPathComponent(tokenName)
    }

    // MARK: the folder

    private static func currentUID() -> uid_t {
        return getuid()
    }

    fileprivate static func statPath(_ path: String) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info
    }

    private static func isDirectory(_ info: stat) -> Bool {
        return (info.st_mode & S_IFMT) == S_IFDIR
    }

    fileprivate static func isSocket(_ info: stat) -> Bool {
        return (info.st_mode & S_IFMT) == S_IFSOCK
    }

    private static func isRegularFile(_ info: stat) -> Bool {
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    // The folder of the channel must be ours, must not be a link, and must
    // not be writable by anyone else. The channel folder itself is made 0700;
    // a folder of the app that was made 0755 before this existed is tightened
    // to 0700 when it is ours.
    static func prepareDirectory(_ directory: URL) throws {
        let path = directory.path
        let parent = directory.deletingLastPathComponent().path
        if statPath(parent) == nil {
            do {
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw ControlChannelError.insecureChannel("The folder of the control channel could not be made.")
            }
        }
        guard let parentInfo = statPath(parent), isDirectory(parentInfo) else {
            throw ControlChannelError.insecureChannel("The parent folder of the control channel is not a folder.")
        }
        guard parentInfo.st_uid == currentUID() else {
            throw ControlChannelError.insecureChannel("The parent folder of the control channel belongs to another user.")
        }
        guard (parentInfo.st_mode & 0o022) == 0 else {
            throw ControlChannelError.insecureChannel("The parent folder of the control channel is writable by other users.")
        }

        if statPath(path) == nil {
            do {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw ControlChannelError.insecureChannel("The folder of the control channel could not be made.")
            }
            _ = chmod(path, 0o700)
        }
        guard let info = statPath(path), isDirectory(info) else {
            throw ControlChannelError.insecureChannel("The folder of the control channel is not a folder or is a link.")
        }
        guard info.st_uid == currentUID() else {
            throw ControlChannelError.insecureChannel("The folder of the control channel belongs to another user.")
        }
        if (info.st_mode & 0o077) != 0 {
            guard chmod(path, 0o700) == 0 else {
                throw ControlChannelError.insecureChannel("The folder of the control channel could not be made private.")
            }
            guard let again = statPath(path), isDirectory(again), again.st_uid == currentUID(),
                  (again.st_mode & 0o077) == 0 else {
                throw ControlChannelError.insecureChannel("The folder of the control channel is not private.")
            }
        }
    }

    // The client side checks the folder before it reads the token or connects:
    // a folder that nobody else can write keeps a socket of someone else out.
    fileprivate static func verifyDirectoryForClient(_ directory: URL) throws {
        guard let info = statPath(directory.path), isDirectory(info) else {
            throw ControlChannelError.noController
        }
        guard info.st_uid == currentUID() else {
            throw ControlChannelError.insecureChannel("The folder of the control channel belongs to another user.")
        }
        guard (info.st_mode & 0o022) == 0 else {
            throw ControlChannelError.insecureChannel("The folder of the control channel is writable by other users.")
        }
    }

    // MARK: the token

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        arc4random_buf(&bytes, bytes.count)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // Constant-time compare: the token is not a secret of the response, but a
    // compare that stops at the first different byte still tells its length
    // and its prefix to a local process that can ask again and again.
    static func sameToken(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8)
        let right = Array(b.utf8)
        guard left.count == right.count, !left.isEmpty else { return false }
        var difference: UInt8 = 0
        for index in 0..<left.count {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    static func isAuthorized(peerUID: uid_t?, expectedToken: String, presentedToken: String?) -> Bool {
        guard let peer = peerUID, peer == getuid() else { return false }
        guard let presented = presentedToken, !presented.isEmpty else { return false }
        return sameToken(expectedToken, presented)
    }

    static func writeToken(in directory: URL) throws -> String {
        let token = randomToken()
        let path = tokenURL(in: directory).path
        let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw ControlChannelError.insecureChannel("The token file of the control channel could not be written.")
        }
        defer { Darwin.close(descriptor) }
        _ = fchmod(descriptor, 0o600)
        let data = Data((token + "\n").utf8)
        var written = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while written < raw.count {
                let count = Darwin.write(descriptor, base.advanced(by: written), raw.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if count == 0 { break }
                written += count
            }
        }
        guard written == data.count else {
            throw ControlChannelError.insecureChannel("The token file of the control channel could not be written.")
        }
        guard let info = statPath(path), isRegularFile(info), info.st_uid == currentUID(),
              (info.st_mode & 0o077) == 0 else {
            throw ControlChannelError.insecureChannel("The token file of the control channel is not private.")
        }
        return token
    }

    static func readToken(in directory: URL) throws -> String {
        try verifyDirectoryForClient(directory)
        let path = tokenURL(in: directory).path
        guard let info = statPath(path) else {
            throw ControlChannelError.noController
        }
        guard isRegularFile(info) else {
            throw ControlChannelError.insecureChannel("The token file of the control channel is not a regular file.")
        }
        guard info.st_uid == currentUID() else {
            throw ControlChannelError.insecureChannel("The token file of the control channel belongs to another user.")
        }
        guard (info.st_mode & 0o077) == 0 else {
            throw ControlChannelError.insecureChannel("The token file of the control channel is readable by other users.")
        }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw ControlChannelError.insecureChannel("The token file of the control channel could not be opened.")
        }
        defer { Darwin.close(descriptor) }
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = read(descriptor, &bytes, bytes.count)
        guard count > 0 else {
            throw ControlChannelError.insecureChannel("The token file of the control channel is empty.")
        }
        let token = String(decoding: bytes[0..<count], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw ControlChannelError.insecureChannel("The token file of the control channel is empty.")
        }
        return token
    }

    // MARK: the socket

    static func peerUser(_ fd: Int32) -> uid_t? {
        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        return uid
    }

    static func peerIsSameUser(_ fd: Int32) -> Bool {
        guard let uid = peerUser(fd) else { return false }
        return uid == currentUID()
    }

    static func setNoSigpipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setSocketTimeout(_ fd: Int32, timeout: TimeInterval) {
        var value = SocketTimeout.timeValue(timeout)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    static func socketAddress(path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let pathBytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < capacity else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            var bytes = pathBytes
            bytes.append(0)
            raw.copyBytes(from: bytes)
        }
        let header = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        address.sun_len = UInt8(header + pathBytes.count + 1)
        return address
    }

    // Removes the socket of a controller that is gone, and refuses to touch a
    // path that is not a socket of ours. A listener that answers means another
    // controller is there, and that is an error and not something to unlink.
    fileprivate static func clearSocketPath(_ url: URL) throws {
        let path = url.path
        guard let info = statPath(path) else { return }
        guard isSocket(info) else {
            throw ControlChannelError.insecureChannel("The path of the control socket is not a socket.")
        }
        guard info.st_uid == currentUID() else {
            throw ControlChannelError.insecureChannel("The control socket belongs to another user.")
        }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        if probe >= 0 {
            setNoSigpipe(probe)
            var result: Int32 = -1
            if var address = socketAddress(path: path) {
                let length = socklen_t(address.sun_len)
                result = withUnsafePointer(to: &address) { pointer -> Int32 in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                        Darwin.connect(probe, generic, length)
                    }
                }
            }
            let error = errno
            Darwin.close(probe)
            if result == 0 {
                throw ControlChannelError.alreadyRunning
            }
            if error != ENOENT && error != ECONNREFUSED && error != EADDRNOTAVAIL {
                throw ControlChannelError.insecureChannel("The old control socket could not be checked.")
            }
        }
        if unlink(path) != 0 && errno != ENOENT {
            throw ControlChannelError.insecureChannel("The old control socket could not be removed.")
        }
    }

    fileprivate static func makeListener(path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ControlChannelError.insecureChannel("The control socket could not be made.")
        }
        setNoSigpipe(descriptor)
        guard var address = socketAddress(path: path) else {
            Darwin.close(descriptor)
            throw ControlChannelError.insecureChannel("The path of the control socket is too long.")
        }
        let length = socklen_t(address.sun_len)
        let bound = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(descriptor, generic, length)
            }
        }
        guard bound == 0 else {
            Darwin.close(descriptor)
            throw ControlChannelError.insecureChannel("The control socket could not be bound.")
        }
        guard chmod(path, 0o600) == 0,
              let info = statPath(path), isSocket(info), info.st_uid == currentUID(),
              (info.st_mode & 0o077) == 0 else {
            Darwin.close(descriptor)
            _ = unlink(path)
            throw ControlChannelError.insecureChannel("The control socket could not be made private.")
        }
        guard Darwin.listen(descriptor, 8) == 0 else {
            Darwin.close(descriptor)
            _ = unlink(path)
            throw ControlChannelError.insecureChannel("The control socket could not be listened on.")
        }
        return descriptor
    }

    // MARK: framing

    static func encodeLine<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return data + Data([0x0A])
    }

    static func writeAll(fd: Int32, data: Data) throws {
        guard !data.isEmpty else { return }
        var sent = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < raw.count {
                let count = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if count < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw ControlChannelError.timeout
                    }
                    throw ControlChannelError.channelError("The connection closed while writing.")
                }
                if count == 0 {
                    throw ControlChannelError.channelError("The connection closed while writing.")
                }
                sent += count
            }
        }
    }

    static func readLine(fd: Int32, maxBytes: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var received: Int = 0
            buffer.withUnsafeMutableBytes { raw in
                received = Darwin.recv(fd, raw.baseAddress, raw.count, 0)
            }
            if received < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw ControlChannelError.timeout
                }
                throw ControlChannelError.channelError("The connection failed while reading.")
            }
            if received == 0 { break }
            data.append(buffer, count: received)
            if let newline = data.firstIndex(of: 0x0A) {
                let lineLength = data.distance(from: data.startIndex, to: newline)
                if lineLength > maxBytes { throw ControlChannelError.tooLarge }
                return data.subdata(in: data.startIndex..<newline)
            }
            if data.count > maxBytes {
                throw ControlChannelError.tooLarge
            }
        }
        if data.isEmpty {
            throw ControlChannelError.badResponse("The connection closed before an answer came.")
        }
        return data
    }

    // MARK: the safe name of a proxy

    // Turns the display label of a proxy into a name that carries no address.
    // The extension and the app name a proxy by its display label, which is
    // "TYPE host:port" when no name was given; that label is matched against
    // the proxies of the profile and replaced by the name (or "proxy <id>").
    // Anything that is still not known out is replaced by "proxy", so an
    // address cannot slip out through a chain or an old label.
    static func safeProxy(_ raw: String, proxies: [ControlProxyLabel]) -> String {
        if raw.isEmpty { return "" }
        var names: [String: String] = [:]
        for proxy in proxies {
            let safe = proxy.name.isEmpty ? "proxy \(proxy.id)" : proxy.name
            names["\(proxy.type.uppercased()) \(proxy.host):\(proxy.port)"] = safe
            names["\(proxy.type.lowercased()) \(proxy.host):\(proxy.port)"] = safe
            names["the proxy \(proxy.id)"] = safe
            names[proxy.id] = safe
        }
        let parts = raw.components(separatedBy: " -> ")
        let mapped = parts.map { part -> String in
            if let known = names[part] { return known }
            if ["DIRECT", "BLOCK", "-"].contains(part) { return part }
            return "proxy"
        }
        return mapped.joined(separator: " -> ")
    }

    fileprivate static func connectForClient(path: String, timeout: TimeInterval) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ControlChannelError.channelError("The control socket could not be made.")
        }
        setNoSigpipe(descriptor)
        setSocketTimeout(descriptor, timeout: timeout)
        guard var address = socketAddress(path: path) else {
            Darwin.close(descriptor)
            throw ControlChannelError.insecureChannel("The path of the control socket is too long.")
        }
        let length = socklen_t(address.sun_len)
        let connected = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(descriptor, generic, length)
            }
        }
        guard connected == 0 else {
            let error = errno
            Darwin.close(descriptor)
            if error == ENOENT || error == ECONNREFUSED {
                throw ControlChannelError.noController
            }
            if error == EAGAIN {
                throw ControlChannelError.timeout
            }
            throw ControlChannelError.channelError("The control socket could not be reached.")
        }
        return descriptor
    }
}

// MARK: - server

// The controller's side of the channel. It starts when a controller is in
// control (the app after launch, or a foreground CLI once its tunnel is up),
// answers one request per connection on a queue of its own, and removes its
// socket and token when it stops.
final class ControlChannelServer {
    typealias Handler = (ControlRequest) -> ControlResponse

    private let directory: URL
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.sdpong.ProxiRoute.control-server", qos: .utility)
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var running = false
    private var token = ""

    init(directory: URL = ControlChannel.defaultDirectory, handler: @escaping Handler) {
        self.directory = directory
        self.handler = handler
    }

    deinit {
        stop()
    }

    func start() throws {
        guard !running else { throw ControlChannelError.alreadyRunning }
        try ControlChannel.prepareDirectory(directory)
        let socketURL = ControlChannel.socketURL(in: directory)
        try ControlChannel.clearSocketPath(socketURL)
        let newToken = try ControlChannel.writeToken(in: directory)
        let descriptor = try ControlChannel.makeListener(path: socketURL.path)
        lock.lock()
        token = newToken
        listener = descriptor
        running = true
        lock.unlock()
        queue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        lock.lock()
        let descriptor = listener
        let wasRunning = running
        listener = -1
        running = false
        lock.unlock()
        guard wasRunning || descriptor >= 0 else { return }
        if descriptor >= 0 {
            shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
        }
        unlink(ControlChannel.socketURL(in: directory).path)
        unlink(ControlChannel.tokenURL(in: directory).path)
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let active = running
            let descriptor = listener
            lock.unlock()
            if !active || descriptor < 0 { break }
            var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&entry, 1, SocketTimeout.milliseconds(ControlChannel.acceptPollSeconds))
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }
            if (entry.revents & Int16(POLLIN)) != 0 {
                let client = accept(descriptor, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    lock.lock()
                    let stillActive = running && listener == descriptor
                    lock.unlock()
                    if !stillActive { break }
                    continue
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.serve(client: client)
                }
            }
            if (entry.revents & (Int16(POLLERR) | Int16(POLLNVAL))) != 0 { break }
        }
    }

    private func serve(client: Int32) {
        defer { Darwin.close(client) }
        ControlChannel.setNoSigpipe(client)
        ControlChannel.setSocketTimeout(client, timeout: ControlChannel.clientTimeout)
        guard let peer = ControlChannel.peerUser(client), peer == getuid() else { return }
        let response: ControlResponse
        do {
            let line = try ControlChannel.readLine(fd: client, maxBytes: ControlChannel.maxRequestBytes)
            response = answer(for: line, peerUID: peer)
        } catch let error as ControlChannelError {
            response = ControlResponse.failure(code: error.code, message: error.message)
        } catch {
            response = ControlResponse.failure(code: "bad_request", message: "The request could not be read.")
        }
        if let data = ControlChannel.encodeLine(response) {
            try? ControlChannel.writeAll(fd: client, data: data)
        }
    }

    private func answer(for line: Data, peerUID: uid_t) -> ControlResponse {
        guard !line.isEmpty else {
            return ControlResponse.failure(code: "bad_request", message: "The request is empty.")
        }
        guard let request = try? JSONDecoder().decode(ControlRequest.self, from: line) else {
            return ControlResponse.failure(code: "bad_request", message: "The request is not valid JSON.")
        }
        guard ControlChannel.isAuthorized(peerUID: peerUID, expectedToken: token,
                                          presentedToken: request.token) else {
            return ControlResponse.failure(code: "unauthorized", message: "The request is not authorized.")
        }
        guard let command = request.command, !command.isEmpty else {
            return ControlResponse.failure(code: "bad_request", message: "The request has no command.")
        }
        switch command {
        case "status", "flows", "reload":
            return handler(request)
        case "kill":
            guard let id = request.id, id > 0 else {
                return ControlResponse.failure(code: "bad_request", message: "kill needs a flow id.")
            }
            return handler(request)
        default:
            return ControlResponse.failure(code: "unknown_command", message: "Unknown command.")
        }
    }
}

// MARK: - client

enum ControlChannelClient {
    // Sends one command with the token of the folder and waits for the answer.
    static func request(command: String, flowId: UInt64? = nil,
                        directory: URL = ControlChannel.defaultDirectory,
                        timeout: TimeInterval = ControlChannel.clientTimeout) throws -> ControlResponse {
        let token = try ControlChannel.readToken(in: directory)
        let request = ControlRequest(token: token, command: command, id: flowId)
        guard let line = ControlChannel.encodeLine(request) else {
            throw ControlChannelError.badResponse("The request could not be written.")
        }
        return try transact(line: line, directory: directory, timeout: timeout)
    }

    // Sends one line exactly as given. The tests use it to send a wrong token
    // or a line that is not JSON; the command path above uses it too.
    static func transact(line: Data, directory: URL = ControlChannel.defaultDirectory,
                         timeout: TimeInterval = ControlChannel.clientTimeout) throws -> ControlResponse {
        try ControlChannel.verifyDirectoryForClient(directory)
        let socketURL = ControlChannel.socketURL(in: directory)
        guard let info = ControlChannel.statPath(socketURL.path) else {
            throw ControlChannelError.noController
        }
        guard ControlChannel.isSocket(info) else {
            throw ControlChannelError.insecureChannel("The path of the control socket is not a socket.")
        }
        guard info.st_uid == getuid() else {
            throw ControlChannelError.insecureChannel("The control socket belongs to another user.")
        }
        guard (info.st_mode & 0o077) == 0 else {
            throw ControlChannelError.insecureChannel("The control socket is readable by other users.")
        }
        let descriptor = try ControlChannel.connectForClient(path: socketURL.path, timeout: timeout)
        defer { Darwin.close(descriptor) }
        var outgoing = line
        if outgoing.last != 0x0A { outgoing.append(0x0A) }
        try ControlChannel.writeAll(fd: descriptor, data: outgoing)
        let reply = try ControlChannel.readLine(fd: descriptor, maxBytes: ControlChannel.maxResponseBytes)
        guard let response = try? JSONDecoder().decode(ControlResponse.self, from: reply) else {
            throw ControlChannelError.badResponse("The controller answered with something that is not a control response.")
        }
        return response
    }
}

