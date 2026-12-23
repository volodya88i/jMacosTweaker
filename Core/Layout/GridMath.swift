/// How tiles are split into rows.
public enum GridMath {
    /// Rows of equal length where that is possible with at least two columns: four tiles are 4 or 2 + 2, never 3 + 1.
    /// Where it is not, the last row is shorter and its tiles are wider.
    public static func rows(count: Int, fitting: Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let most = min(max(fitting, 1), count)
        let columns = stride(from: most, to: 1, by: -1).first { count % $0 == 0 } ?? most
        return stride(from: 0, to: count, by: columns).map { $0..<min($0 + columns, count) }
    }
}
