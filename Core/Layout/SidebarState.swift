/// Whether the window shows its sidebar. The user's choice and the room for it are kept apart, so a sidebar that folded
/// away because the window became narrow comes back when there is room again, and one the user hid stays hidden.
public struct SidebarState: Equatable, Sendable {
    public private(set) var isHiddenByUser: Bool
    public private(set) var hasRoom = true

    /// Extra width before the sidebar comes back, so it does not flicker while an edge is dragged around the limit.
    public static let returnMargin = 24.0

    public init(isHiddenByUser: Bool) {
        self.isHiddenByUser = isHiddenByUser
    }

    public var isVisible: Bool { !isHiddenByUser && hasRoom }

    /// `needed` is the width at which the sidebar and the narrowest page fit beside each other.
    public mutating func windowResized(to width: Double, needed: Double) {
        if width < needed {
            hasRoom = false
        } else if hasRoom || width >= needed + Self.returnMargin {
            hasRoom = true
        }
    }

    public mutating func hide() {
        isHiddenByUser = true
    }

    /// The caller widens the window if it is too narrow.
    public mutating func show() {
        isHiddenByUser = false
        hasRoom = true
    }
}
