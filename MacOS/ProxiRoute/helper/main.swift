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
