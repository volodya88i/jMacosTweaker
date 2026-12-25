import Foundation

/// A stretch in which one app used the most.
public struct HistoryBlock: Hashable, Sendable, Identifiable {
    public let start: Date
    public var end: Date
    public let app: AppIdentity
    /// The hottest level reached meanwhile.
    public var level: HeatLevel
    public var id: Date { start }
}

/// A stretch without records.
public struct HistoryGap: Hashable, Sendable, Identifiable {
    public let start: Date
    public let end: Date
    public let isSleep: Bool
    public var id: Date { start }
}

/// Prepares records for a chart of limited width.
public enum HistoryLayout {
    /// Below this nothing was worth naming.
    public static let minimumWatts = 1.0
    public static let minimumCores = 0.3

    /// Cuts the time into `cells`, names the app that used the most in each, and joins equal neighbors. This way no block
    /// is too narrow for its icon, however often the main app changed.
    public static func blocks(_ points: [HistoryPoint], from start: Date, to end: Date, cells: Int) -> [HistoryBlock] {
        let length = end.timeIntervalSince(start) / Double(max(cells, 1))
        guard length > 0, cells > 0 else { return [] }
        struct Cell {
            var use: [AppIdentity: Double] = [:]
            var level = HeatLevel.calm
        }
        var filled = [Cell?](repeating: nil, count: cells)
        for point in points {
            let position = Int(point.start.timeIntervalSince(start) / length)
            guard position >= 0, position < cells else { continue }
            var cell = filled[position] ?? Cell()
            cell.level = max(cell.level, point.level)
            if let main = point.main, main.watts.map({ $0 >= minimumWatts }) ?? (main.cpu >= minimumCores) {
                cell.use[main.app, default: 0] += (main.watts ?? main.cpu) * Double(point.minutes)
            }
            filled[position] = cell
        }
        var blocks: [HistoryBlock] = []
        for (position, cell) in filled.enumerated() {
            guard let cell, let top = cell.use.max(by: { ($0.value, $1.key.id) < ($1.value, $0.key.id) })?.key else { continue }
            let from = start.addingTimeInterval(Double(position) * length), until = from.addingTimeInterval(length)
            if let last = blocks.last, last.app == top, from.timeIntervalSince(last.end) < length / 2 {
                blocks[blocks.count - 1].end = until
                blocks[blocks.count - 1].level = max(last.level, cell.level)
            } else {
                blocks.append(HistoryBlock(start: from, end: until, app: top, level: cell.level))
            }
        }
        return blocks
    }

    /// Runs of points without a hole between them, so a line is never drawn across a night. With the display off there is
    /// one look a minute, which can miss a minute by a second, so up to two missing minutes are no hole.
    public static func runs(_ points: [HistoryPoint], step: Int) -> [[HistoryPoint]] {
        var runs: [[HistoryPoint]] = []
        for point in points {
            if let last = runs.last?.last, point.start.timeIntervalSince(last.start) <= max(Double(step) * 90, 190) {
                runs[runs.count - 1].append(point)
            } else {
                runs.append([point])
            }
        }
        return runs
    }

    /// Holes between runs, and one at the end if nothing was written lately. A hole that begins around a sleep event is
    /// sleep. Time before the first record is no hole: there was nothing to miss.
    public static func gaps(_ points: [HistoryPoint], events: [HistoryEvent], step: Int, until end: Date) -> [HistoryGap] {
        let width = Double(step) * 60
        let sleeps = events.filter { $0.kind == .sleep }.map(\.time)
        func gap(_ from: Date, _ to: Date) -> HistoryGap {
            HistoryGap(start: from, end: to, isSleep: sleeps.contains { $0 > from.addingTimeInterval(-width - 120) && $0 < from.addingTimeInterval(width + 120) })
        }
        let runs = runs(points, step: step)
        var gaps: [HistoryGap] = []
        for (before, after) in zip(runs, runs.dropFirst()) {
            guard let last = before.last, let first = after.first else { continue }
            gaps.append(gap(last.start.addingTimeInterval(width), first.start))
        }
        if let last = points.last?.start.addingTimeInterval(width), end.timeIntervalSince(last) > max(width, 180) { gaps.append(gap(last, end)) }
        return gaps
    }
}
