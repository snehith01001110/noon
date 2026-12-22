import Foundation

/// A terminal's grid.
public struct TerminalCells: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
}

/// Where another device's grid goes on this screen (PH15): at its own size, scaled down
/// whole, never cut off nor enlarged, at the top.
public struct TerminalFit: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var scale: Double

    public init?(_ cells: TerminalCells, cellWidth: Double, cellHeight: Double, into width: Double, by height: Double) {
        guard cells.columns > 0, cells.rows > 0, cellWidth > 0, cellHeight > 0, width > 0, height > 0 else { return nil }
        // Half a point over: a width of exactly n cells could round down to n − 1.
        self.width = cellWidth * Double(cells.columns) + 0.5
        self.height = cellHeight * Double(cells.rows) + 0.5
        scale = min(1, width / self.width, height / self.height)
    }
}
