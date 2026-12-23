import CoreGraphics
import Foundation

enum Side: Int {
    case upright = 0, left = 1, right = 3
}

struct BoardGeometry {
    enum Arrow { case up, down, left, right }

    struct Zoom: Equatable {
        var scale: CGFloat = 1
        var offset: CGSize = .zero
    }

    let width: Int
    let height: Int
    let turn: Int
    let tile: CGFloat
    let grid: CGRect
    let viewport: CGSize
    let zoom: Zoom
    let pixel: CGFloat

    var columns: Int { turn % 2 == 0 ? width : height }
    var rows: Int { turn % 2 == 0 ? height : width }

    init(width: Int, height: Int, viewport: CGSize, displayScale: CGFloat,
         side: Side = .upright, zoom: Zoom = Zoom()) {
        self.width = width
        self.height = height
        self.viewport = viewport
        self.zoom = zoom
        pixel = 1 / displayScale
        let w = ((side == .upright ? viewport.width : viewport.height) - 32) * displayScale
        let h = ((side == .upright ? viewport.height : viewport.width) - 32) * displayScale
        let normal = floor(min(w / CGFloat(width), h / CGFloat(height)))
        let turned = floor(min(w / CGFloat(height), h / CGFloat(width)))
        turn = (side.rawValue + (turned > normal ? 1 : 0)) % 4
        tile = max(1, normal, turned) * zoom.scale / displayScale
        let gridWidth = CGFloat(turn % 2 == 0 ? width : height) * tile
        let gridHeight = CGFloat(turn % 2 == 0 ? height : width) * tile
        grid = CGRect(x: (viewport.width - gridWidth) / 2 + zoom.offset.width,
                      y: (viewport.height - gridHeight) / 2 + zoom.offset.height,
                      width: gridWidth, height: gridHeight)
    }

    func zoomed(from: CGPoint, to: CGPoint, factor: CGFloat) -> Zoom {
        let scale = min(4, zoom.scale * factor)
        guard scale > 1 else { return Zoom() }
        let ratio = scale / zoom.scale
        func offset(_ value: CGFloat, gridSize: CGFloat, available: CGFloat) -> CGFloat {
            let limit = max(0, (gridSize * ratio + 32 - available) / 2)
            return min(limit, max(-limit, value - available / 2))
        }
        return Zoom(scale: scale, offset: CGSize(
            width: offset(to.x + (grid.midX - from.x) * ratio, gridSize: grid.width, available: viewport.width),
            height: offset(to.y + (grid.midY - from.y) * ratio, gridSize: grid.height, available: viewport.height)
        ))
    }

    /// The current zoom, or the whole board if the square is out of view.
    func showing(_ index: Int) -> Zoom {
        CGRect(origin: .zero, size: viewport).contains(rect(index)) ? zoom : Zoom()
    }

    func position(_ index: Int) -> (column: Int, row: Int) {
        let x = index % width, y = index / width
        switch turn {
        case 1: return (height - 1 - y, x)
        case 2: return (width - 1 - x, height - 1 - y)
        case 3: return (y, width - 1 - x)
        default: return (x, y)
        }
    }

    func rect(_ index: Int) -> CGRect {
        let (x, y) = position(index)
        return CGRect(x: grid.minX + CGFloat(x) * tile, y: grid.minY + CGFloat(y) * tile,
                      width: tile, height: tile)
    }

    func index(column x: Int, row y: Int) -> Int? {
        guard (0..<columns).contains(x), (0..<rows).contains(y) else { return nil }
        switch turn {
        case 1: return (height - 1 - x) * width + y
        case 2: return (height - 1 - y) * width + width - 1 - x
        case 3: return x * width + width - 1 - y
        default: return y * width + x
        }
    }

    func index(at point: CGPoint) -> Int? {
        index(column: Int(floor((point.x - grid.minX) / tile)), row: Int(floor((point.y - grid.minY) / tile)))
    }

    func moving(_ cursor: Int?, _ arrow: Arrow) -> Int {
        guard let cursor else { return index(column: 0, row: 0)! }
        var (x, y) = position(cursor)
        switch arrow {
        case .up: y -= 1
        case .down: y += 1
        case .left: x -= 1
        case .right: x += 1
        }
        return index(column: x, row: y) ?? cursor
    }

    func traverse(from start: CGPoint, to end: CGPoint, visit: (Int) -> Void) {
        let x = (start.x - grid.minX) / tile, y = (start.y - grid.minY) / tile
        let dx = end.x - start.x, dy = end.y - start.y
        let lastColumn = Int(floor((end.x - grid.minX) / tile))
        let lastRow = Int(floor((end.y - grid.minY) / tile))
        var column = Int(floor(x)), row = Int(floor(y))
        // Step across each grid boundary in path order, crossing both at a corner.
        while column != lastColumn || row != lastRow {
            let nextX = CGFloat(column + (dx > 0 ? 1 : 0))
            let nextY = CGFloat(row + (dy > 0 ? 1 : 0))
            let tx = column == lastColumn ? .infinity : (nextX - x) / dx
            let ty = row == lastRow ? .infinity : (nextY - y) / dy
            if tx <= ty { column += dx > 0 ? 1 : -1 }
            if ty <= tx { row += dy > 0 ? 1 : -1 }
            if let cell = index(column: column, row: row) { visit(cell) }
        }
    }
}
