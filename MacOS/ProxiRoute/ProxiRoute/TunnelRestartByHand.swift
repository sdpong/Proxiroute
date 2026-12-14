import Foundation

// What the app does when the person asks for the tunnel to be restarted.
//
// The window says that the traffic of this machine is not proxied, and the
// tunnel of the app is not always the tunnel that takes the traffic over:
// it may be up while the extension does not answer it.  A start alone would
// not change that, because the tunnel that is up is the one that does not
// work.  So the tunnel goes down first, and it comes up again when it is
// really down.
//
// The decision is said here and not in the view model, so that it can be
// checked on its own: these are the cases a person runs into.
enum TunnelRestartByHand {

    /// What the app does with the asking of the person.
    enum Decision: Equatable {
        /// The tunnel is down: it is started.
        case startTheTunnel
        /// The tunnel is up: it is stopped, and it is started again when it
        /// says that it is down.
        case stopTheTunnelAndStartItAgain
        /// Nothing is done: a start of the tunnel is on its way already.
        case nothingToDo
    }

    /// What is done with the asking of the person.
    ///
    /// - Parameters:
    ///   - tunnelIsUp: the tunnel of the app is up - the session of it is
    ///     there - whether or not it takes the traffic over.  A tunnel that
    ///     is up and does not take the traffic over is the case this is
    ///     here for: a start alone would leave it as it is.
    ///   - theTunnelIsComingUp: the tunnel of the app is not up, and it is
    ///     coming up: a start of it is on its way, or a restart of it that the
    ///     person asked for is on its way.  The person is asking for something
    ///     that is already on its way, so nothing is done: a second start
    ///     would be a second tunnel.
    static func decide(tunnelIsUp: Bool, theTunnelIsComingUp: Bool) -> Decision {
        // A tunnel that is coming up is not overtaken: the tunnel of that
        // start is the tunnel that is coming up, and a second start would
        // be a second tunnel.
        if theTunnelIsComingUp { return .nothingToDo }
        if tunnelIsUp { return .stopTheTunnelAndStartItAgain }
        return .startTheTunnel
    }

    /// Whether the tunnel is to be started: it is down, and no start of it has
    /// been asked of the system.
    ///
    /// This is the question of a restart and not the question of the person:
    /// the restart of the person is on its way, and its mark says nothing
    /// about whether a start has been asked of the system.
    static func theTunnelIsToBeStarted(tunnelIsUp: Bool, aStartIsOnItsWay: Bool) -> Bool {
        return !tunnelIsUp && !aStartIsOnItsWay
    }
}
