import Core
import Foundation
import HelperCore
import IOKit
import IOKit.pwr_mgt
import os
import Shared
import SystemConfiguration

/// Owns the listener and the control loop. All state goes through one serial queue. The loop timer exists only while
/// something is being controlled, so an idle helper does nothing at all.
final class HelperDaemon: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.jmacostweaker.helper", category: "daemon")
    fileprivate static let maxPayload = 64 * 1024

    // IOMessage.h defines these as macros, which Swift does not import.
    private static let messageCanSystemSleep: natural_t = 0xE000_0270
    private static let messageSystemWillSleep: natural_t = 0xE000_0280
    private static let messageSystemHasPoweredOn: natural_t = 0xE000_0300

    private let queue = DispatchQueue(label: "com.jmacostweaker.helper.control", qos: .userInitiated)
    /// For `pmset`, a separate program that could take its time. Fans must never wait for it.
    private let energyQueue = DispatchQueue(label: "com.jmacostweaker.helper.energy")
    private let core: ControlCore
    private let pin: PinnedClient?
    private let listener = NSXPCListener(machServiceName: helperMachServiceName)
    private var timer: (any DispatchSourceTimer)?
    /// Looks after the loop from a queue of its own, which a hang in the loop cannot hold up.
    private let watchdog = Watchdog()
    private let watchQueue = DispatchQueue(label: "com.jmacostweaker.helper.watchdog", qos: .userInitiated)
    private var watchTimer: (any DispatchSourceTimer)?
    private var powerPort: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private var rootPowerConnection: io_connect_t = 0
    private var signalSource: (any DispatchSourceSignal)?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(core: ControlCore, pin: PinnedClient?) {
        self.core = core
        self.pin = pin
        super.init()
    }

    func run() -> Never {
        // First of all, so a stop during the restore below still finishes it.
        handleTermination()
        queue.sync {
            step(isLong: true) { core.start(now: now) }
            Self.logger.notice("Startup restore finished, \(ProcessInfo.processInfo.systemUptime, privacy: .public) s after boot")
        }
        listener.delegate = self
        listener.resume()
        Self.logger.notice("Listening, \(ProcessInfo.processInfo.systemUptime, privacy: .public) s after boot")
        registerForPower()
        dispatchMain()
    }

    // MARK: Connections

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let token = Self.auditToken(of: connection) else { return false }
        let identity = CodeInspector.identity(auditToken: token)
        if let rejection = ClientVerifier.check(identity: identity, pin: pin) {
            Self.logger.error("Rejected a client: \(String(describing: rejection), privacy: .public)")
            return false
        }
        // Enforced by the system on every message, in addition to the check above. The check above has already
        // refused a pin that is not plain hex, so nothing can be injected into the requirement text.
        if let pin { connection.setCodeSigningRequirement("cdhash H\"\(pin.cdhash.lowercased())\"") }
        connection.exportedInterface = NSXPCInterface(with: HelperXPC.self)
        let client = ClientID(process: withUnsafeBytes(of: token) { Data($0) }, user: connection.effectiveUserIdentifier)
        connection.exportedObject = ClientSession(daemon: self, client: client)
        let closed: @Sendable () -> Void = { [weak self] in self?.connectionClosed(client) }
        connection.invalidationHandler = closed
        // Counted before the connection can close. The other order let a connection that died at once be counted down
        // first and up second, so the count never reached zero again and the app quitting went unnoticed.
        queue.async { self.core.clientConnected(client, now: self.now) }
        connection.resume()
        return true
    }

    private func connectionClosed(_ client: ClientID) {
        queue.async {
            self.core.clientDisconnected(client, now: self.now)
            self.rearm()
        }
    }

    /// The token is not public API on `NSXPCConnection`. Without it, the connection is refused.
    private static func auditToken(of connection: NSXPCConnection) -> audit_token_t? {
        // Asking for a key that is gone would end the helper.
        guard connection.responds(to: NSSelectorFromString("auditToken")),
              let value = connection.value(forKey: "auditToken") as? NSValue else { return nil }
        var token = audit_token_t()
        value.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        return token
    }

    /// Nil while nobody is logged in at the screen.
    private static func consoleUser() -> UInt32? {
        var user: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &user, nil) as String?, name != "loginwindow" else { return nil }
        return user
    }

    // MARK: Requests

    /// Calls `body` on the control queue if `client` may change something, and answers with its error or the new state.
    fileprivate func change(for client: ClientID, reply: @escaping @Sendable (Data?) -> Void, _ body: @escaping @Sendable () -> String?) {
        queue.async {
            guard client.mayWrite(consoleUser: Self.consoleUser()) else { return self.refuseOtherUser(reply: reply) }
            let error = body()
            reply(self.encodedReply(error: error))
        }
    }

    fileprivate func status(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async { reply(self.encodedReply(error: nil)) }
    }

    fileprivate func heartbeat(from client: ClientID) {
        queue.async { self.core.heartbeat(from: client, now: self.now) }
    }

    /// On the control queue.
    fileprivate func applyFans(_ request: FanRequest, from client: ClientID) -> String? {
        step(isLong: !core.hasReadSensors) { Self.message(core.applyFans(request, from: client, now: now)) }
    }

    /// On the control queue.
    fileprivate func applyCharge(_ request: ChargeRequest) -> String? {
        step(isLong: core.listsSensorsNext) { Self.message(core.applyCharge(request, now: now)) }
    }

    /// On the control queue.
    fileprivate func restoreDefaults() -> String? {
        step(isLong: false) { core.restoreDefaults() }
        return nil
    }

    /// Runs `/usr/bin/pmset` with arguments built from two closed enums. Nothing from the request reaches it as text.
    fileprivate func applyEnergy(_ request: EnergyRequest, for client: ClientID, reply: @escaping @Sendable (Data?) -> Void) {
        guard client.mayWrite(consoleUser: Self.consoleUser()) else { return refuseOtherUser(reply: reply) }
        energyQueue.async {
            let error = EnergyControl.apply(request, run: PowerTool.run)
            if let error { Self.logger.error("\(error, privacy: .public)") }
            // The status in the reply belongs to the control queue.
            self.queue.async { reply(self.encodedReply(error: error)) }
        }
    }

    /// Hands one checked number to macOS's own charge limit. It never waits for the effect, which can take a minute.
    fileprivate func applyChargeLimit(_ request: ChargeLimitRequest, for client: ClientID, reply: @escaping @Sendable (Data?) -> Void) {
        guard client.mayWrite(consoleUser: Self.consoleUser()) else { return refuseOtherUser(reply: reply) }
        energyQueue.async {
            let error = SystemChargeLimit.apply(request.limit)
            if let error { Self.logger.error("\(error, privacy: .public)") }
            self.queue.async { reply(self.encodedReply(error: error)) }
        }
    }

    private func refuseOtherUser(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async { reply(self.encodedReply(error: "Another user is using this Mac now, so nothing was changed.")) }
    }

    fileprivate func refuse(reply: @escaping @Sendable (Data?) -> Void) {
        queue.async { reply(self.encodedReply(error: "The request could not be read.")) }
    }

    private static func message(_ result: Result<Void, ControlCore.RequestError>) -> String? {
        guard case let .failure(error) = result else { return nil }
        return error.message
    }

    private func encodedReply(error: String?) -> Data? {
        try? JSONEncoder().encode(HelperReply(status: core.status(protocolVersion: helperProtocolVersion), error: error))
    }

    // MARK: Loop

    /// Everything that reads or writes hardware runs through here, so the watchdog sees a hang wherever it happens.
    private func step<Value>(isLong: Bool, _ body: () -> Value) -> Value {
        watchdog.begin(isLong: isLong)
        startWatching()
        let result = body()
        rearm()
        return result
    }

    private func startWatching() {
        guard watchTimer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: watchQueue)
        source.schedule(deadline: .now() + Watchdog.interval, repeating: Watchdog.interval, leeway: .milliseconds(500))
        source.setEventHandler { [watchdog] in
            guard watchdog.look() else { return }
            Self.logger.fault("The control loop hangs. Restarting, which hands the fans back.")
            // Not `exit`, which could wait for the queue that hangs. launchd starts the helper again after a failure, and
            // its first act is to undo what the restore record lists.
            _exit(EXIT_FAILURE)
        }
        source.resume()
        watchTimer = source
    }

    private func rearm() {
        watchdog.end(expectsMore: core.needsTimer)
        if !core.needsTimer {
            watchTimer?.cancel()
            watchTimer = nil
        }
        if core.needsTimer {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let previous = self.core.lastError
                self.step(isLong: self.core.listsSensorsNext) { self.core.tick(now: self.now) }
                if let error = self.core.lastError, error != previous {
                    Self.logger.error("\(error, privacy: .public)")
                }
            }
            source.resume()
            timer = source
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    // MARK: Power and exit

    private func registerForPower() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        rootPowerConnection = IORegisterForSystemPower(context, &powerPort, { context, _, message, argument in
            guard let context else { return }
            let daemon = Unmanaged<HelperDaemon>.fromOpaque(context).takeUnretainedValue()
            daemon.powerEvent(message: message, argument: argument)
        }, &powerNotifier)
        if let powerPort { IONotificationPortSetDispatchQueue(powerPort, queue) }
    }

    /// Runs on `queue`. Sleep is acknowledged only after fans are back under system control.
    private func powerEvent(message: natural_t, argument: UnsafeMutableRawPointer?) {
        switch message {
        case Self.messageSystemWillSleep:
            step(isLong: true) { core.willSleep(now: now) }
            Self.logger.notice("Sleep: fans under control after hand-back: \(self.core.status(protocolVersion: helperProtocolVersion).fansUnderControl.count, privacy: .public)")
            IOAllowPowerChange(rootPowerConnection, Int(bitPattern: argument))
        case Self.messageCanSystemSleep:
            IOAllowPowerChange(rootPowerConnection, Int(bitPattern: argument))
        case Self.messageSystemHasPoweredOn:
            step(isLong: true) { core.didWake(now: now) }
            Self.logger.notice("Wake: control evaluated")
        default:
            break
        }
    }

    /// `launchctl bootout`, uninstall and shutdown all send SIGTERM.
    private func handleTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { exit(0) }
            self.step(isLong: true) { self.core.prepareForExit() }
            exit(0)
        }
        source.resume()
        signalSource = source
    }
}

/// What one connection can ask for. Each has its own, so the daemon knows whose request it is.
private final class ClientSession: NSObject, HelperXPC, @unchecked Sendable {
    private let daemon: HelperDaemon
    private let client: ClientID

    init(daemon: HelperDaemon, client: ClientID) {
        self.daemon = daemon
        self.client = client
    }

    func status(reply: @escaping @Sendable (Data?) -> Void) {
        daemon.status(reply: reply)
    }

    func heartbeat() {
        daemon.heartbeat(from: client)
    }

    func applyFans(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard let decoded = decode(FanRequest.self, from: request) else { return daemon.refuse(reply: reply) }
        daemon.change(for: client, reply: reply) { [daemon, client] in daemon.applyFans(decoded, from: client) }
    }

    func applyCharge(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard let decoded = decode(ChargeRequest.self, from: request) else { return daemon.refuse(reply: reply) }
        daemon.change(for: client, reply: reply) { [daemon] in daemon.applyCharge(decoded) }
    }

    func applyEnergy(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard let decoded = decode(EnergyRequest.self, from: request) else { return daemon.refuse(reply: reply) }
        daemon.applyEnergy(decoded, for: client, reply: reply)
    }

    func applyChargeLimit(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard let decoded = decode(ChargeLimitRequest.self, from: request) else { return daemon.refuse(reply: reply) }
        daemon.applyChargeLimit(decoded, for: client, reply: reply)
    }

    func restoreDefaults(reply: @escaping @Sendable (Data?) -> Void) {
        daemon.change(for: client, reply: reply) { [daemon] in daemon.restoreDefaults() }
    }

    private func decode<Request: Decodable>(_ type: Request.Type, from data: Data) -> Request? {
        guard data.count <= HelperDaemon.maxPayload else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
