import Foundation

/// When to dial a second connection next to a silent WiFi one.
///
/// A WiFi stall leaves two ways out: the live TCP connection recovers by
/// itself, or it stays stuck in retransmission backoff after the radio is
/// back. Cutting early loses the first, waiting for the liveness timeout pays
/// for the second in frozen seconds. So the live connection is kept and one
/// spare is dialed beside it: whichever answers first carries the session.
///
/// One spare at a time, on purpose: piling handshakes onto a stalled network
/// feeds the stall (see `MacSender.dialTimeout`).
enum ParallelRedial {
    /// Two missed receiver pings (one every 2s).
    static let silenceBeforeDialing: TimeInterval = 4
    /// A spare's own handshake can fall into backoff too; replace it then.
    static let spareLifetime: TimeInterval = 4

    enum Action: Equatable {
        /// Leave things as they are.
        case none
        /// Dial a spare, dropping the previous one if it is still trying.
        case dial
    }

    /// `spareAge` is nil when no spare is being dialed. From
    /// `livenessTimeout` on, the regular watchdog takes over.
    static func action(silence: TimeInterval, livenessTimeout: TimeInterval,
                       spareAge: TimeInterval?) -> Action {
        guard silence > silenceBeforeDialing, silence <= livenessTimeout else { return .none }
        guard let spareAge else { return .dial }
        return spareAge >= spareLifetime ? .dial : .none
    }
}
