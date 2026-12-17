import Foundation

// The name of a proxy, as the log carries it and as the window shows it.
//
// The extension does not write the address of a proxy down: it writes the id
// of the proxy, because the log of the machine is read by other people
// sometimes and the address of a remote proxy is not theirs to read.
//
// The app knows the list of the proxies, so it can turn the id back into the
// name that the window has always shown.
//
// This file is in the shared folder, so the extension has it as well: the
// messages of the provider channel are shown in the window and in the
// terminal, where the name of the proxy has always been shown, and the
// extension is the one who answers them.  The log of the machine keeps the
// id; the messages of the channel carry the name.
enum ProxyLabelText {

    // The way the log names a proxy by its id, e.g. "the proxy 125".
    static let prefix = "the proxy "

    // Turns a label of the log into the name the window shows.
    //
    //   "the proxy 125"                 -> "SOCKS5 10.0.0.1:1080"
    //   "the proxy 125 -> the proxy 12" -> "SOCKS5 10.0.0.1:1080 -> HTTP 10.0.0.2:8080"
    //
    // A label that carries no id is left as it is, and an id that is not in
    // the list is left as it is too: the window then says which proxy the log
    // was about, and not where that proxy is.
    static func resolved(_ label: String, labels: [String: String]) -> String {
        guard label.contains(prefix) else { return label }
        return label.split(separator: " -> ").map { part in
            let piece = String(part)
            guard piece.hasPrefix(prefix) else { return piece }
            let id = String(piece.dropFirst(prefix.count))
            guard let name = labels[id] else { return piece }
            return name
        }.joined(separator: " -> ")
    }

    // The same, but the list of the names is asked for only when the label
    // carries an id.
    //
    // The extension holds the list of the proxies behind a lock, and the lock
    // is not taken when the label is a name already.
    static func resolved(_ label: String, names: () -> [String: String]) -> String {
        guard label.contains(prefix) else { return label }
        return resolved(label, labels: names())
    }
}
