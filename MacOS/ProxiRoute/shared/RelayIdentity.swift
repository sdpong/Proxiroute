import Foundation

// How a proxy is named in the log of the machine.
//
// The log is read by other people sometimes, and the address of a remote
// proxy is not theirs to read.  A proxy is named by the id the app gave it
// when the id is known, and by a short digest of its address when it is
// not.
//
// The digest is the same in every process and in every run.  The hasher of
// swift is not used for it: that one salts its seed per process, and the
// book of the questions over tcp is written by the provider of the dns and
// read in the tunnel, which are two processes.
//
// A digest does not say the address.  It says that two lines are about the
// same proxy, and a person who does not know the list of the proxies of the
// machine cannot read the address out of it.
enum RelayIdentity {
    // What the log says about a proxy.
    //
    // The id when there is one, and the digest of the address when there is
    // not.
    static func label(id: String, address: String) -> String {
        let name = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return "the proxy " + name }
        return "the proxy #" + digest(of: address)
    }

    // A short digest of a string: the same in every process and every run.
    //
    // It is the fnv-1a of the bytes of the string, written in sixteen digits
    // of hex, so that the name of a proxy is the same length every time and
    // two proxies do not get the same name by accident.
    static func digest(of text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in Array(text.utf8) {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        var out = String(hash, radix: 16)
        while out.count < 16 { out = "0" + out }
        return out
    }
}
