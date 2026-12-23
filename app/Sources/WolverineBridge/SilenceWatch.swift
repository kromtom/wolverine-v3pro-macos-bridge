/// Detects a pad that went away while its receiver stayed plugged in: USB then reports no error and
/// reads only time out. An idle pad may be silent too, so silence alone proves nothing. The watch
/// therefore asks the pad for an acknowledgement (gip_ping) and trusts missing answers only in a
/// session where the pad has answered before. If it never answers, the watch stays off.
struct SilenceWatch {
    enum Action: Equatable { case idle, ping, answers, unsupported, lost }

    static let interval: Duration = .seconds(5) // quiet time before a ping, and time between pings
    static let maxPings = 3                     // unanswered pings before giving up

    private var packets: Int32
    private var pongs: Int32
    private var heardAt: ContinuousClock.Instant
    private var nextPing: ContinuousClock.Instant
    private var sent = 0           // pings since the last packet, or since the start while !answered
    private var answered = false
    private var off = false

    /// Starts when the handshake completes; the counters are the totals at that moment.
    init(now: ContinuousClock.Instant, packets: Int32, pongs: Int32) {
        self.packets = packets
        self.pongs = pongs
        heardAt = now
        // The first ping goes out even during play: only a pad that is still on can answer.
        nextPing = now + .seconds(1)
    }

    /// Call after every poll with the running totals from gip_stats_t.
    mutating func update(now: ContinuousClock.Instant, packets: Int32, pongs: Int32) -> Action {
        if packets != self.packets {
            self.packets = packets
            heardAt = now
            if answered { sent = 0 }
        }
        if !answered, pongs != self.pongs {
            answered = true
            off = false
            sent = 0
            return .answers
        }
        if off || now < nextPing { return .idle }
        if answered, now - heardAt < Self.interval { return .idle }
        if sent >= Self.maxPings {
            if answered { return .lost }
            off = true
            return .unsupported
        }
        sent += 1
        nextPing = now + Self.interval
        return .ping
    }
}
