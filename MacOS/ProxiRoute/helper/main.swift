import Foundation

// The helper of the gateway mode.
//
// It is started by the system, as root, and it waits on a unix socket for
// the app to ask it things.
//
// The build is a command line tool of its own, and it is built by the
// scripts of the package (scripts/build-helper.sh), not by the Xcode
// project: the helper is a program of root and it has nothing to do with
// the window of the app.
//
// The C file of the ioctl is linked into it, because the ioctl needs a
// pointer and Swift cannot give one to Darwin's ioctl.

// The one thing that is done without the socket.
//
// The card of the machine is given the resolvers it had, and the helper is
// the one that takes the ipv6 resolver of the card away. So the helper puts
// the resolvers back before it goes away - and the installer asks it to, on
// the way out, so that a machine whose helper is taken away is not left with
// a card that has no ipv6 resolver.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "restore-resolvers" {
    if let memory = DNSResolvers.readMemory() {
        let servers = memory.fromDHCP ? [] : memory.original
        if DNSResolvers.setResolvers(servers, of: memory.service) {
            DNSResolvers.forgetMemory()
            print("The resolvers of \(memory.service) were put back.")
        } else {
            print("The resolvers of \(memory.service) could not be put back.")
        }
    } else {
        print("The card of the machine was not given other resolvers.")
    }
    exit(0)
}

// The pool of what the system hands over.
//
// The helper is a program that runs for days, and it waits on its socket on
// the main thread. What Objective-C hands over is given back when the pool of
// the thread is emptied, and a thread without a pool never empties one: the
// helper would then keep every buffer it ever read - and it reads the
// answer of pfctl and of netstat every second, for as long as it is up.
//
// So the whole run of the helper happens inside a pool, and every question
// that is answered gets a pool of its own on top of it.
let helper = GatewayHelper()
let status = autoreleasepool { helper.run() }
exit(status)
