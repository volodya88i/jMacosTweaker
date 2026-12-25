/// Decides when a difference between what the owner wants and what the helper holds is worth a request.
///
/// An answer, yes or no, counts until something changes. A request refused for good must not go out again every few
/// seconds, and one the helper gave up by itself, such as at 110 °C, must not come back without the owner.
public struct RequestGate<Request: Equatable & Sendable>: Sendable {
    private var answered: Request?
    private var unanswered: Request?
    /// The owner just chose something. Sent even if it was answered before: pressing a mode again means asking again.
    public private(set) var isAsked = false

    public init() {}

    public mutating func ask() {
        isAsked = true
        unanswered = nil
    }

    /// The helper starts with nothing, or something other than silence stood in the way. Earlier answers are void.
    public mutating func forget() {
        answered = nil
        unanswered = nil
    }

    /// A request without an answer waits for this, so whoever calls it sets the pace.
    public mutating func retry() {
        unanswered = nil
    }

    /// Leaves it at that until the owner, or something else that is wanted, says otherwise.
    public mutating func giveUp(on request: Request) {
        answered = request
        unanswered = nil
        isAsked = false
    }

    /// Something still has to be sent. `isHeld` means the helper needs no request to do what is wanted.
    public func isOpen(_ wanted: Request, isHeld: Bool) -> Bool {
        isAsked || (answered != wanted && !isHeld)
    }

    /// True if the request should go out now. The caller then sends it and reports back with `finish`.
    public mutating func take(_ wanted: Request, isHeld: Bool) -> Bool {
        // Something else is in effect now, so what was answered before counts as new when it is wanted again.
        if isHeld, answered != wanted { answered = nil }
        guard isOpen(wanted, isHeld: isHeld), unanswered != wanted else { return false }
        isAsked = false
        return true
    }

    public mutating func finish(_ request: Request, answered wasAnswered: Bool) {
        if wasAnswered {
            answered = request
            unanswered = nil
        } else {
            // What the helper holds now is unknown, and what was asked for still stands.
            answered = nil
            unanswered = request
            isAsked = true
        }
    }
}
