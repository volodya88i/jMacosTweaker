import Foundation

/// Empty tiles between Dock icons, a feature of the Dock that has no button anywhere. They live in the same list as the
/// apps, so only that list is changed and everything else in it is kept as it is.
public enum DockGaps {
    static let list = PreferenceKey("com.apple.dock", "persistent-apps")

    private static func tiles(in store: any PreferenceStoring) -> [[String: Any]]? {
        store.value(list)?.propertyList as? [[String: Any]]
    }

    private static func isGap(_ tile: [String: Any]) -> Bool {
        (tile["tile-type"] as? String)?.hasSuffix("spacer-tile") ?? false
    }

    public static func count(in store: any PreferenceStoring) -> Int {
        tiles(in: store)?.count(where: isGap) ?? 0
    }

    /// At the right end of the apps. The user drags it into place, or out of the Dock to remove it.
    /// Does nothing if the list cannot be read, because writing a new one would empty the Dock.
    public static func add(small: Bool, in store: any PreferenceStoring) {
        guard var tiles = tiles(in: store) else { return }
        tiles.append(["tile-type": small ? "small-spacer-tile" : "spacer-tile", "tile-data": [String: Any]()])
        _ = store.set(list, to: TweakValue(propertyList: tiles))
    }

    public static func removeAll(in store: any PreferenceStoring) {
        guard let tiles = tiles(in: store) else { return }
        _ = store.set(list, to: TweakValue(propertyList: tiles.filter { !isGap($0) }))
    }
}
