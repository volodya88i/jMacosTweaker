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

    /// How much of a running app is on the efficiency cores.
    enum Placement {
        case confined, partly, refused
    }

    private(set) var apps: [App]
    /// By bundle, for the apps that are running.
    private(set) var placements: [String: Placement] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var confined: [String: Set<pid_t>] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var launches: (any NSObjectProtocol)?
    private static let key = "tweaks.efficiencyApps"

    @ObservationIgnored private let find: @Sendable (Set<String>) -> [String: Set<pid_t>]
    @ObservationIgnored private let move: (Bool, pid_t) -> Bool

    init(
        defaults: UserDefaults,
        find: @escaping @Sendable (Set<String>) -> [String: Set<pid_t>] = { EfficiencyCores.processes(of: $0) },
        move: @escaping (Bool, pid_t) -> Bool = { EfficiencyCores.set($0, for: $1) }
    ) {
        self.find = find
        self.move = move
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
        release(find([app.path]).values.reduce(into: []) { $0.formUnion($1) })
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
            if !placements.isEmpty { placements = [:] }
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
        let find = find
        let found = await Task.detached { find(bundles) }.value
        // The list can have changed while the processes were being looked up.
        var moved: [String: Set<pid_t>] = [:]
        var now: [String: Placement] = [:]
        for (bundle, pids) in found where apps.contains(where: { $0.path == bundle }) {
            var done = pids.intersection(confined[bundle] ?? [])
            for pid in pids.subtracting(done) where move(true, pid) { done.insert(pid) }
            moved[bundle] = done
            now[bundle] = done.count == pids.count ? .confined : done.isEmpty ? .refused : .partly
        }
        confined = moved
        if now != placements { placements = now }
    }

    /// Looks the processes up again, so a process ID reused by something else is never touched.
    func releaseAll() {
        loop?.cancel()
        loop = nil
        release(find(Set(apps.map(\.path))).values.reduce(into: []) { $0.formUnion($1) })
        confined = [:]
        if !placements.isEmpty { placements = [:] }
    }

    private func release(_ pids: Set<pid_t>) {
        for pid in pids { _ = move(false, pid) }
    }

    private func save() {
        if apps.isEmpty { defaults.removeObject(forKey: Self.key) } else if let data = try? JSONEncoder().encode(apps) { defaults.set(data, forKey: Self.key) }
    }
}
