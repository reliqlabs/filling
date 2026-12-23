import FillingCore
import SwiftUI

struct PuzzleBoard: View {
    @ObservedObject var game: GameModel
    let snapshot: Snapshot
    let side: Side
    let acceptsInput: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom = BoardGeometry.Zoom()
    @State private var highlight = false

    var body: some View {
        GeometryReader { proxy in
            let board = BoardGeometry(width: Int(snapshot.params.width), height: Int(snapshot.params.height),
                                      viewport: proxy.size, displayScale: displayScale, side: side, zoom: zoom)
            let selected = game.selected
            let cursor = game.cursor
            let hinted = game.hinted
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                    .frame(width: board.grid.width + 16, height: board.grid.height + 16)
                    .position(x: board.grid.midX, y: board.grid.midY)
                Canvas { context, _ in
                    BoardPainter(board: board, cells: snapshot.cells, selected: selected, cursor: cursor, hinted: hinted)
                        .draw(in: &context)
                }
                .accessibilityRepresentation {
                    VStack(spacing: 0) {
                        ForEach(0..<board.rows, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<board.columns, id: \.self) { column in
                                    square(row: row, column: column, on: board)
                                }
                            }
                        }
                    }
                    .frame(width: board.grid.width, height: board.grid.height)
                    .position(x: board.grid.midX, y: board.grid.midY)
                }
                Color.white.opacity(highlight ? 0.55 : 0)
                    .frame(width: board.grid.width, height: board.grid.height)
                    .position(x: board.grid.midX, y: board.grid.midY)
                    .accessibilityHidden(true)
                BoardInput(game: game, board: board, zoom: $zoom, enabled: acceptsInput && !game.busy)
                    .accessibilityHidden(true)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .onChange(of: proxy.size) { _ in zoom = .init() }
            .onChange(of: game.boardNumber) { _ in zoom = .init() }
            .onChange(of: hinted) { index in
                guard let index, let snapshot = game.snapshot else { return }
                zoom = board.showing(index)
                if UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: "Hint: "
                        + describe(snapshot.cells[index], at: board.position(index))
                        + (snapshot.completed ? ". Board complete" : ""))
                }
            }
            .onChange(of: game.successes) { _ in
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                highlight = true
            }
            .task(id: highlight) {
                guard highlight else { return }
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 200 : 80))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { highlight = false }
            }
        }
    }

    private func square(row: Int, column: Int, on board: BoardGeometry) -> some View {
        let index = board.index(column: column, row: row)!
        let hint = game.hinted == index ? ", from a hint" : ""
        return Button { game.select(index) } label: {
            Color.clear.frame(width: board.tile, height: board.tile)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(describe(snapshot.cells[index], at: (column, row)) + hint)
        .accessibilityAddTraits(game.selected.contains(index) ? .isSelected : [])
    }

    private func describe(_ cell: Cell, at position: (column: Int, row: Int)) -> String {
        let value = cell.isClue ? "clue \(cell.value)" : cell.value == 0 ? "blank" : String(cell.value)
        let error = cell.state == .error ? ", in an error" : ""
        return "Row \(position.row + 1), column \(position.column + 1), \(value)\(error)"
    }
}

private struct BoardPainter {
    let board: BoardGeometry
    let cells: [Cell]
    let selected: Set<Int>
    let cursor: Int?
    let hinted: Int?

    func draw(in context: inout GraphicsContext) {
        let grid = board.grid, tile = board.tile
        let visible = CGRect(origin: .zero, size: board.viewport)
        let thick = max(board.pixel * 2, (tile / board.pixel / 16).rounded() * board.pixel)
        let thin = min(1, max(board.pixel, tile / 64))
        let font = Font.system(size: tile * 0.75)
        var digits: [UInt8: GraphicsContext.ResolvedText] = [:]
        var walls = Path(grid)
        var lines = Path()
        for x in 1..<board.columns {
            let px = grid.minX + CGFloat(x) * tile
            lines.move(to: CGPoint(x: px, y: grid.minY))
            lines.addLine(to: CGPoint(x: px, y: grid.maxY))
        }
        for y in 1..<board.rows {
            let py = grid.minY + CGFloat(y) * tile
            lines.move(to: CGPoint(x: grid.minX, y: py))
            lines.addLine(to: CGPoint(x: grid.maxX, y: py))
        }
        for (index, cell) in cells.enumerated() {
            let rect = board.rect(index)
            guard rect.intersects(visible) else { continue }
            if selected.contains(index) {
                context.fill(Path(rect), with: .color(Color(white: 179/255)))
            } else if index == hinted {
                context.fill(Path(rect), with: .color(Color(red: 1, green: 230/255, blue: 128/255)))
            } else if cell.state == .error {
                context.fill(Path(rect), with: .color(Color(red: 1, green: 217/255, blue: 217/255)))
            } else if cell.state == .complete {
                context.fill(Path(rect), with: .color(Color(white: 230/255)))
            }
            if cell.value > 0 {
                if digits[cell.value] == nil { digits[cell.value] = context.resolve(Text(String(cell.value)).font(font)) }
                var digit = digits[cell.value]!
                digit.shading = .color(cell.isClue ? .black : Color(red: 0, green: 0.6, blue: 0))
                context.draw(digit, at: CGPoint(x: rect.midX, y: rect.midY))
            }
            if cell.wallRight { wall(&walls, rect, edge: board.turn) }
            if cell.wallBelow { wall(&walls, rect, edge: (board.turn + 1) % 4) }
        }
        context.stroke(lines, with: .color(.black), lineWidth: thin)
        context.stroke(walls, with: .color(.black), style: StrokeStyle(lineWidth: thick, lineCap: .square))
        if let cursor {
            let outline = board.rect(cursor).insetBy(dx: tile / 8, dy: tile / 8)
            context.stroke(Path(outline), with: .color(Color(white: 128/255)), lineWidth: thick)
        }
    }

    private func wall(_ path: inout Path, _ rect: CGRect, edge: Int) {
        if edge % 2 == 0 {
            let x = edge == 0 ? rect.maxX : rect.minX
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        } else {
            let y = edge == 1 ? rect.maxY : rect.minY
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
    }
}
