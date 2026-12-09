import Foundation

// What the app does with a restart of the tunnel that is on its way.
//
// The restart stops the tunnel and starts it again with the configuration of
// now. Three things can come in between: the person can stop the tunnel by
// hand - the app is going away, or the switch is pressed - the tunnel can
// take its time to go down, and the stop can fail and leave the tunnel up.
//
// A tunnel that is started while the old one is still going down is a tunnel
// that stays down, and the rules of before are the ones that keep running.
// So the tunnel has to say that it is down before it is started again.
//
// A tunnel that is going down is waited for: it is on its way down and it
// will come. The machine is without a proxy while it comes down, and starting
// the tunnel again is the only way to give the proxy back.
//
// A tunnel that is up and is not going down has a stop that did not take.
// Starting it again would not change that, so the person is told that the
// rules that are running are the ones from before.
//
// The decision is said here and not in the view model, so that it can be
// checked on its own: these are the cases a person runs into.
enum TunnelRestartPlan {

    /// What the app does with the restart that is on its way.
    enum Decision: Equatable {
        /// The tunnel is really down: it is started again.
        case startTheTunnel
        /// The tunnel is still going down, or the wait is not over yet: the
        /// wait goes on.
        case keepWaiting
        /// Nothing is started: the person stopped the tunnel, or the tunnel
        /// did not come down in time.
        case giveUp
    }

    /// What the tunnel says about itself.
    enum State: Equatable {
        /// It is down: it can be started again.
        case down
        /// It is on its way down: it is waited for.
        case goingDown
        /// It is up: the stop did not take.
        case up
    }

    /// What is done with the restart that is on its way.
    ///
    /// - Parameters:
    ///   - stoppedByHand: the person stopped the tunnel, or the app is going
    ///     away. It is not started again behind their back.
    ///   - state: what the tunnel says about itself.
    ///   - pastTheLimit: the wait for a tunnel that is up has reached its
    ///     limit. Such a tunnel is not started: the stop did not take, and
    ///     starting it again would not change that.
    static func decide(stoppedByHand: Bool, state: State, pastTheLimit: Bool) -> Decision {
        if stoppedByHand { return .giveUp }
        switch state {
        case .down:
            return .startTheTunnel
        case .goingDown:
            // It is on its way down and it will come. The wait goes on, even
            // past the limit: the machine is without a proxy while it comes
            // down, and this is the only way to give the proxy back.
            return .keepWaiting
        case .up:
            return pastTheLimit ? .giveUp : .keepWaiting
        }
    }
}
