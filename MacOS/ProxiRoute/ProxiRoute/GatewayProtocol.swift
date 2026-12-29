import Foundation

// The words between the app and the helper of the gateway mode.
//
// The helper runs as root and does the three things that need root: it loads
// the rules of the packet filter, it turns the forwarding of the machine on
// and off, and it asks the kernel where a redirected connection was going.
// The app does everything else: it takes the redirected connections in, asks
// the helper where each one was going, decides by the rules where it goes,
// and carries the bytes.
//
// The two sides are separate programs, so they need a language of their own.
// It is kept here, in a file of its own, because a language that is written
// twice is a language with two meanings: the app would ask for one thing and
// the helper would hear another, and the two would only meet at runtime.
//
// The wire is a unix socket, and every message is one line of JSON. A line
// is a whole message: the socket is a stream, and the reader waits for the
// newline that ends it. JSON is used because it is already in the app and it
// carries the names of the fields, so a message says what it is without a
// manual.
//
// The socket lives in /var/run, which is the place for the things that only
// exist while the machine is up. The helper makes it, with the mode that lets
// the people of the machine talk to it and nobody else.

enum GatewayProtocol {

    // Where the socket is.
    //
    // /var/run is emptied when the machine boots, and the helper makes the
    // socket again when it starts, so nothing of it is left over from the
    // last time.
    static let socketPath = "/var/run/com.sdpong.proxiroute.helper.sock"

    // The name of the environment variable that says where the socket is.
    //
    // It is only there for the test of the helper: the test runs it as an
    // ordinary person, and an ordinary person cannot make a socket in
    // /var/run. The helper that is installed always uses the place above.
    static let socketPathVariable = "PROXIROUTE_HELPER_SOCKET"

    // Where the socket is, right now.
    //
    // The environment has the last word, and it is only the test that sets
    // it.
    static var socketPathInUse: String {
        if let path = ProcessInfo.processInfo.environment[socketPathVariable], !path.isEmpty {
            return path
        }
        return socketPath
    }

    // May a helper take the socket at this path?
    //
    // The helper of the gateway mode is a program of root, and the socket of
    // the machine is where the app asks its questions.
    //
    // A helper that is run as somebody else may not take that socket: the
    // socket of the machine belongs to the helper of the system, and a helper
    // of another user that takes it answers the app with the answers of a
    // program that cannot open /dev/pf - and the app takes that for the
    // truth.
    //
    // It was measured on the nineteenth of November: a helper of a test was
    // run as the user of the console without being told where its socket was,
    // so it fell back to the socket of the machine and took it, and the app
    // was told "Permission denied" every twelve seconds for forty seconds.
    //
    // So a helper that is not root has to be told where its socket is, and
    // the path of the machine is not a path it may take.
    static func socketPathIsAllowed(path: String, isRoot: Bool) -> Bool {
        if isRoot { return true }
        return path != socketPath
    }

    // Why the socket is not allowed, when it is not.
    //
    // It says what to do about it: a helper that is not root is not broken,
    // it is only in the wrong place.
    static func reasonTheSocketIsNotAllowed(path: String) -> String {
        return "The helper is not root, and \(path) is the socket of the machine: "
            + "a helper that is not root may not take it. "
            + "Tell it where its socket is with \(socketPathVariable), and it will run there."
    }

    // What the app can ask the helper to do.
    //
    // The names of the commands are the words of the language, and they are
    // written down here so that both sides spell them the same way.
    enum Command: String, Codable {
        // Is the helper there, and what is it doing?
        case status
        // Turn the gateway on: load the rules of the filter and turn the
        // forwarding of the machine on.
        case enable
        // Turn the gateway off: put the rules of the machine back and turn
        // the forwarding off.
        case disable
        // Where was this connection going before it was redirected?
        case lookup
        // Take the ipv6 resolver of the card of the machine away, or put it
        // back.
        //
        // The questions of the machine that go to an ipv4 resolver are taken
        // into the tunnel by the provider of the dns proxy, and the ones that
        // go to an ipv6 resolver are not: they go out in plain text, with the
        // names in them. So the card must not be given the ipv6 resolver
        // while the entry of the dns proxy is on.
        case resolvers
        // Put the ipv6 Router Advertisement settings in place while the
        // gateway is on, or take the advertisements back when they are off.
        case routerAdvertisement
    }

    // The ipv6 Router Advertisement settings of the gateway.
    //
    // The clients are named by their MAC address, their IPv4 address or
    // their IPv6 link-local address. The helper sends a Router Advertisement
    // to each of them (unicast) and to nobody else.
    struct RouterAdvertisement: Codable, Equatable {
        var enabled: Bool
        var clients: [String]

        init(enabled: Bool = false, clients: [String] = []) {
            self.enabled = enabled
            self.clients = clients
        }
    }

    // What the app asks.
    //
    // The fields that a command does not need are left out.
    struct Request: Codable, Equatable {
        // which command
        var command: Command
        // the interface the traffic of the network comes in through
        var interface: String?
        // the port the redirected traffic is taken in on
        var redirectPort: Int?
        // the address the redirected traffic is taken in on
        //
        // The address of this machine on the interface, and not the loopback:
        // the answer of the filter has to come from the same place the
        // traffic was sent to, or the kernel does not recognise it.
        var redirectAddress: String?
        // WP14: the ipv6 address the ipv6 traffic of the clients is taken in
        // on. Absent in a question of an older app; the helper then uses the
        // ipv6 address of the interface when there is one.
        var redirectAddressV6: String?
        // the addresses of the proxies of the app
        //
        // The traffic to a proxy does not go through a proxy, or the proxy
        // would be talking to itself.
        var proxyHosts: [String]?
        // WP05: who may use the gateway. Absent in a question of an older
        // app, and then the helper keeps the old behaviour: every client is
        // allowed.
        var accessPolicy: GatewayAccessControl? = nil
        // the ipv6 Router Advertisement settings of the gateway. Absent in a
        // question of an older app, and then no Router Advertisement is sent.
        var routerAdvertisement: RouterAdvertisement? = nil
        // the address of the client that opened the connection
        var clientAddress: String?
        // the port the client opened the connection from
        var clientPort: Int?
        // the address the connection was going to before it was redirected
        var destinationAddress: String?
        // the port the connection was going to before it was redirected
        var destinationPort: Int?
        // the protocol of the flow: "TCP" or "UDP"
        var transport: String?
        // what to do with the resolvers of the card of the machine
        //
        // "entry-on" - the entry of the dns proxy is on: the ipv6 resolver is
        // taken away. "entry-off" - the entry is off: the card is given the
        // resolvers it had. "state" - nothing is to be done, the helper is
        // asked what it knows.
        var resolverMode: String?
        // The IPv4 address of the client whose Wi-Fi Calling datagrams are
        // redirected in the proxy server mode. When it is present the helper
        // only redirects UDP 500 and 4500 of this client and keeps the
        // forwarding and NAT of its traffic; the web and DNS of the gateway
        // mode are not taken over.
        var wfcClient: String?

        // the question of where a connection was going
        static func lookup(clientAddress: String, clientPort: Int,
                           destinationAddress: String, destinationPort: Int,
                           transport: String = "TCP") -> Request {
            return Request(command: .lookup,
                           clientAddress: clientAddress,
                           clientPort: clientPort,
                           destinationAddress: destinationAddress,
                           destinationPort: destinationPort,
                           transport: transport)
        }

        // the question of turning the gateway on
        static func enable(interface: String, redirectPort: Int,
                           redirectAddress: String? = nil,
                           redirectAddressV6: String? = nil,
                           proxyHosts: [String] = [],
                           accessPolicy: GatewayAccessControl? = nil,
                           routerAdvertisement: RouterAdvertisement? = nil) -> Request {
            return Request(command: .enable, interface: interface, redirectPort: redirectPort,
                           redirectAddress: redirectAddress,
                           redirectAddressV6: redirectAddressV6,
                           proxyHosts: proxyHosts,
                           accessPolicy: accessPolicy,
                           routerAdvertisement: routerAdvertisement)
        }

        // the question of the ipv6 Router Advertisements while the gateway
        // is already on
        static func routerAdvertisement(_ settings: RouterAdvertisement) -> Request {
            return Request(command: .routerAdvertisement, routerAdvertisement: settings)
        }

        // the question of turning on only the Wi-Fi Calling redirect for one
        // client in the proxy server mode
        static func enableForWFC(interface: String, redirectPort: Int,
                                 redirectAddress: String? = nil,
                                 clientAddress: String) -> Request {
            return Request(command: .enable, interface: interface, redirectPort: redirectPort,
                           redirectAddress: redirectAddress, wfcClient: clientAddress)
        }

        // the question of turning the gateway off
        static func disable() -> Request {
            return Request(command: .disable)
        }

        // the question of whether the helper is there
        static func status() -> Request {
            return Request(command: .status)
        }

        // the question of the resolvers of the card of the machine
        static func resolvers(mode: String) -> Request {
            return Request(command: .resolvers, resolverMode: mode)
        }
    }

    // What the helper answers.
    //
    // Every answer says whether it worked. An answer that says "it worked"
    // without saying what happened is of no use to the person in front of the
    // window, so the answers carry words that can be shown.
    struct Response: Codable, Equatable {
        // did the command do what it was asked to do
        var ok: Bool
        // what happened, in words. empty when nothing needs saying.
        var message: String?
        // the version of the helper that answered
        var version: String?

        // is the gateway on right now
        var gatewayEnabled: Bool?
        // is the filter turned on
        var filterEnabled: Bool?
        // is the forwarding of the machine on
        var forwardingEnabled: Bool?
        // are the rules of the gateway in the filter right now
        //
        // The helper remembers that it put them there, and the machine may
        // have taken them back: the filter is then on with the rules of the
        // machine alone, and the traffic of the clients goes straight to the
        // router of the network.
        var rulesInPlace: Bool?
        // the interface the traffic comes in through
        var interface: String?
        // the port the redirected traffic is taken in on
        var redirectPort: Int?
        // the address the redirected traffic is taken in on
        var redirectAddress: String?
        // WP14: the ipv6 address the redirected traffic is taken in on, and
        // whether the helper speaks the ipv6 language of the gateway.
        var redirectAddressV6: String?
        var supportsIPv6: Bool?
        // the address of the client, when the answer is about one connection
        var clientAddress: String?
        // where the connection was going before it was redirected
        var originalAddress: String?
        // the port the connection was going to before it was redirected
        var originalPort: Int?
        // whether the ipv6 resolver of the card of the machine is taken away
        //
        // It is taken away while the entry of the dns proxy is on: the
        // questions that go to it would go out in plain text, with the names
        // in them, and the provider of the dns proxy does not take them into
        // the tunnel.
        var resolversHidden: Bool?
        // the resolvers the card of the machine is given now
        var resolvers: [String]?
        // the service of the card whose resolvers they are
        var resolverService: String?
        // WP05: the access control language the helper speaks. It is absent
        // in an answer of an older helper, and the app must not take that
        // silence for a helper that enforces a policy.
        var accessControlVersion: Int?
        // WP05: whether the helper enforces a gateway access policy at all.
        var supportsAccessControl: Bool?
        // WP05: the fingerprint of the policy the rules were armed with.
        var accessPolicyFingerprint: String?
        // whether the helper speaks the ipv6 Router Advertisement language,
        // and whether the service is sending advertisements right now
        var supportsRouterAdvertisement: Bool?
        var routerAdvertisementActive: Bool?
        // whether the helper understands the Wi-Fi Calling client redirect
        var supportsWFC: Bool?

        // an answer that says it worked
        static func success(message: String? = nil, version: String? = nil) -> Response {
            return Response(ok: true, message: message, version: version)
        }

        // an answer that says it did not work, and why
        static func failure(message: String) -> Response {
            return Response(ok: false, message: message)
        }
    }

    // The version of the language.
    //
    // It is in every answer, so that an app and a helper that do not know
    // each other can say so instead of talking past each other.
    //
    // Version 2 added the gateway access policy (WP05). An older helper
    // ignores the policy field it does not know, so the app reads the
    // capability of the helper before it asks for a policy that denies a
    // client; the helper's own version constant moves with this one.
    static let version = "2"

    // The version of the access control language of the gateway.
    static let accessControlVersion = 1

    // The fingerprint of a policy.
    //
    // The helper says which policy its rules were armed with, and the app
    // compares that answer with the policy it wants to be in force. The
    // rules in the filter only say that some rules of the gateway are there;
    // they do not say that they are the rules of the policy of now.
    static func accessPolicyFingerprint(_ policy: GatewayAccessControl?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(policy ?? GatewayAccessControl())) ?? Data()
        var hash: UInt64 = 1469598103934665603
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    // Whether a policy changes who may use the gateway.
    //
    // A policy that is off, or that allows every client and denies none, is
    // the old behaviour: it does not need a helper that knows about access
    // control. Anything else is a promise to the person in front of the
    // window, and it may only be made when the helper can keep it.
    static func policyNeedsEnforcement(_ policy: GatewayAccessControl?) -> Bool {
        guard let policy = policy, policy.enabled else { return false }
        return policy.defaultPolicy == .deny || !policy.deniedClients.isEmpty
    }

    // Whether the helper that answered speaks the access control language.
    static func helperSupportsAccessControl(_ response: Response) -> Bool {
        return response.supportsAccessControl == true
            && (response.accessControlVersion ?? 0) >= accessControlVersion
    }

    // Whether the helper that answered has the given policy in force.
    static func helperAppliesPolicy(_ response: Response, policy: GatewayAccessControl?) -> Bool {
        guard helperSupportsAccessControl(response) else { return false }
        return response.accessPolicyFingerprint == accessPolicyFingerprint(policy)
    }

    // The one line of a message.
    //
    // The line ends with a newline, and the line has no newline in the
    // middle: a message is one line, and the reader takes everything up to
    // the first newline it sees.
    static func encode(_ request: Request) -> Data? {
        let encoder = JSONEncoder()
        guard var data = try? encoder.encode(request) else { return nil }
        data.append(0x0A)
        return data
    }

    // The one line of an answer.
    static func encode(_ response: Response) -> Data? {
        let encoder = JSONEncoder()
        guard var data = try? encoder.encode(response) else { return nil }
        data.append(0x0A)
        return data
    }

    // What a line says.
    static func decodeRequest(_ data: Data) -> Request? {
        return try? JSONDecoder().decode(Request.self, from: data)
    }

    // What a line says.
    static func decodeResponse(_ data: Data) -> Response? {
        return try? JSONDecoder().decode(Response.self, from: data)
    }
}
