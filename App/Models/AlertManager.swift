import Core
import Foundation
import SwiftUI
import UserNotifications

/// Where alerts go. Tests have their own.
@MainActor
protocol Notifying {
    func requestPermission()
    func post(id: String, title: String, body: String)
}

/// The system's notifications. It is also their delegate, because without one macOS shows no banner while this app is in
/// front.
final class SystemNotifier: NSObject, Notifying, UNUserNotificationCenterDelegate {
    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}

/// Says once that charging reached the limit. It speaks again only after the level was at least 2 points below.
struct ChargeLimitAlert {
    private var armed = true
    private var last: (percent: Int, charging: Bool)?

    mutating func reached(percent: Int, limit: Int, charging: Bool) -> Bool {
        let previous = last
        last = (percent, charging)
        if percent <= limit - 2 { armed = true }
        guard armed, percent >= limit, let previous, previous.percent < limit, charging || previous.charging else { return false }
        armed = false
        return true
    }
}

/// Optional threshold notifications. Holds sampling demand only while a notification is enabled.
@MainActor
final class AlertManager {
    private static let cooldown: TimeInterval = 15 * 60

    private let settings: AppSettings
    private let store: MonitorStore
    private let notifier: any Notifying
    private var lastSent: [String: TimeInterval] = [:]
    private var lastDemand: [SampleDemand]?
    private var limitAlert = ChargeLimitAlert()
    /// The active limit, supplied by whoever knows it.
    var chargeLimit: () -> Int? = { nil }
    /// What makes the Mac hot, in the words the window uses. Nil until it is known.
    var explanation: () -> (title: String, reason: String)? = { nil }

    init(settings: AppSettings, store: MonitorStore, notifier: any Notifying = SystemNotifier()) {
        self.settings = settings
        self.store = store
        self.notifier = notifier
    }

    func settingsChanged() {
        var demand: [SampleDemand] = []
        if settings.stored.notifyHighTemperature { demand.append(SampleDemand(sources: [.temperatureSummary, .apps], interval: 30)) }
        if settings.stored.notifyChargeLimit { demand.append(SampleDemand(sources: [.battery], interval: 60)) }
        guard demand != lastDemand else { return }
        if !demand.isEmpty, lastDemand?.isEmpty ?? true { notifier.requestPermission() }
        lastDemand = demand
        let engine = store.engine
        Task { await engine.setDemands(owner: "alerts", demand, whileDisplaysSleep: true) }
    }

    func evaluate() {
        if settings.stored.notifyHighTemperature, let hottest = store.sensors.summary?.hottest, hottest >= settings.stored.highTemperatureAt {
            let now = ProcessInfo.processInfo.systemUptime
            if lastSent["temperature"].map({ now - $0 >= Self.cooldown }) ?? true {
                lastSent["temperature"] = now
                let reading = String(localized: "Hottest sensor: \(Format.temperature(hottest, unit: settings.stored.temperatureUnit))")
                let cause = explanation()
                notifier.post(id: "temperature", title: cause?.title ?? String(localized: "High temperature"), body: cause.map { "\($0.reason). \(reading)" } ?? reading)
            }
        }
        guard settings.stored.notifyChargeLimit, let limit = chargeLimit(), let battery = store.battery.current else {
            limitAlert = ChargeLimitAlert()
            return
        }
        if limitAlert.reached(percent: battery.percent, limit: limit, charging: battery.state == .charging) {
            notifier.post(id: "chargeLimit", title: String(localized: "Charge limit reached"), body: String(localized: "Battery is at \(battery.percent)%."))
        }
    }
}

/// One line under the alert switches when macOS will not show what they promise.
struct NotificationPermissionNote: View {
    /// Whether any alert is on.
    let isOn: Bool
    @State private var denied = false

    var body: some View {
        VStack(alignment: .leading) {
            if isOn, denied {
                Text("Notifications are turned off for Gliese in System Settings, so no alert can show.")
                    .foregroundStyle(.orange)
            }
        }
        // The answer to the first question arrives whenever the owner gives it, so it is asked until there is one.
        .task(id: isOn) {
            while isOn, !Task.isCancelled, await read() == .notDetermined { try? await Task.sleep(for: .seconds(2)) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { _ = await read() }
        }
    }

    private func read() async -> UNAuthorizationStatus {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        denied = status == .denied
        return status
    }
}
