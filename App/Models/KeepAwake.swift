import Foundation
import IOKit.pwr_mgt
import Observation

/// Keeps the Mac from falling asleep on its own, for a while or until told otherwise. macOS drops the request by itself
/// if this app quits or crashes. Closing the lid still puts the Mac to sleep.
@MainActor
@Observable
final class KeepAwake {
    struct Session: Equatable {
        /// Nil means until it is turned off.
        var until: Date?
        var keepsDisplayOn: Bool
    }

    static let durations: [(seconds: TimeInterval?, title: String)] = [
        (30 * 60, String(localized: "30 minutes")), (3600, String(localized: "1 hour")), (2 * 3600, String(localized: "2 hours")),
        (5 * 3600, String(localized: "5 hours")), (nil, String(localized: "Until turned off"))
    ]

    private(set) var session: Session?
    /// Why the last request did not work.
    private(set) var error: String?
    @ObservationIgnored private let take: (_ type: String, _ name: String) -> IOPMAssertionID?
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var ending: Task<Void, Never>?

    init(take: @escaping (_ type: String, _ name: String) -> IOPMAssertionID? = KeepAwake.assert) {
        self.take = take
    }

    private nonisolated static func assert(_ type: String, _ name: String) -> IOPMAssertionID? {
        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &identifier)
        return result == kIOReturnSuccess ? identifier : nil
    }

    func start(for seconds: TimeInterval?, keepsDisplayOn: Bool) {
        stop()
        let type = keepsDisplayOn ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard let identifier = take(type, "Gliese: Keep Awake") else {
            error = String(localized: "macOS refused to keep the Mac awake.")
            return
        }
        assertion = identifier
        session = Session(until: seconds.map { Date().addingTimeInterval($0) }, keepsDisplayOn: keepsDisplayOn)
        guard let seconds else { return }
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        ending?.cancel()
        ending = nil
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
        if session != nil { session = nil }
        if error != nil { error = nil }
    }

    var status: String {
        guard let session else { return String(localized: "The Mac sleeps as usual.") }
        guard let until = session.until else { return String(localized: "Awake until you turn it off.") }
        return String(localized: "Awake until \(until.formatted(date: .omitted, time: .shortened)).")
    }
}
