import AppKit
import Core
import Observation

/// Apps the user wants on the efficiency cores only. The list is kept between launches and applied while this app runs.
/// Quitting gives every app its normal priority back.
@MainActor
@Observable
final class EfficiencyModel {
    struct App: Codable, Hashable, Identifiable {
        var path: String
        var name: String
        var id: String { path }
    }

    private(set) var apps: [App]
    /// Bundles with at least one process confined now.
    private(set) var active: Set<String> = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var confined: [String: Set<pid_t>] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var launches: (any NSObjectProtocol)?
    private static let key = "tweaks.efficiencyApps"

    init(defaults: UserDefaults) {
        self.defaults = defaults
        apps = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([App].self, from: $0) } ?? []
    }

    /// Ordinary apps that are open, without this one and the Finder, whose slowness would look like a broken Mac.
    var candidates: [App] {
        let taken = Set(apps.map(\.path))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier && $0.bundleIdentifier != "com.apple.finder" }
            .compactMap { app in app.bundleURL.map { App(path: $0.path, name: app.localizedName ?? $0.deletingPathExtension().lastPathComponent) } }
            .filter { !taken.contains($0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func add(_ app: App) {
        guard !apps.contains(where: { $0.path == app.path }) else { return }
        apps.append(app)
        save()
        restart()
    }

    func remove(_ app: App) {
        apps.removeAll { $0.path == app.path }
        save()
        release(EfficiencyCores.processes(of: [app.path]).values.reduce(into: []) { $0.formUnion($1) })
        confined[app.path] = nil
        restart()
    }

    /// At launch, and after every change of the list. No list means no work at all.
    func restart() {
        loop?.cancel()
        loop = nil
        if let launches { NSWorkspace.shared.notificationCenter.removeObserver(launches) }
        launches = nil
        guard !apps.isEmpty else {
            if !active.isEmpty { active = [] }
            return
        }
        launches = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.apply() }
        }
        // Apps start helper processes at any time, browsers one per tab, so the list of processes is looked at again.
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.apply()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func apply() async {
        let bundles = Set(apps.map(\.path))
        let found = await Task.detached { EfficiencyCores.processes(of: bundles) }.value
        // The list can have changed while the processes were being looked up.
        for (bundle, pids) in found where apps.contains(where: { $0.path == bundle }) {
            for pid in pids.subtracting(confined[bundle] ?? []) { EfficiencyCores.set(true, for: pid) }
        }
        confined = found
        let now = Set(found.keys)
        if now != active { active = now }
    }

    /// Looks the processes up again, so a process ID reused by something else is never touched.
    func releaseAll() {
        loop?.cancel()
        loop = nil
        release(EfficiencyCores.processes(of: Set(apps.map(\.path))).values.reduce(into: []) { $0.formUnion($1) })
        confined = [:]
        if !active.isEmpty { active = [] }
    }

    private func release(_ pids: Set<pid_t>) {
        for pid in pids { EfficiencyCores.set(false, for: pid) }
    }

    private func save() {
        if apps.isEmpty { defaults.removeObject(forKey: Self.key) } else if let data = try? JSONEncoder().encode(apps) { defaults.set(data, forKey: Self.key) }
    }
}
