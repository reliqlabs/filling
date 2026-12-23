import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import Logic
#endif

struct BoardGeometryTests {
    let portrait = CGSize(width: 390, height: 596)
    let landscape = CGSize(width: 596, height: 390)

    @Test(arguments: [false, true])
    func turnsPreservePhysicalCellCenters(wide: Bool) {
        let width = wide ? 13 : 9, height = wide ? 9 : 13
        let upright = BoardGeometry(width: width, height: height, viewport: portrait, displayScale: 3)
        let right = BoardGeometry(width: width, height: height, viewport: landscape, displayScale: 3, side: .right)
        let left = BoardGeometry(width: width, height: height, viewport: landscape, displayScale: 3, side: .left)
        #expect(upright.turn == (wide ? 1 : 0))
        #expect(upright.tile == 119 / CGFloat(3))
        for index in 0..<(width * height) {
            let rect = upright.rect(index)
            let a = CGPoint(x: rect.midY, y: portrait.width - rect.midX)
            let b = CGPoint(x: portrait.height - rect.midY, y: rect.midX)
            #expect(abs(right.rect(index).midX - a.x) < 0.001)
            #expect(abs(right.rect(index).midY - a.y) < 0.001)
            #expect(abs(left.rect(index).midX - b.x) < 0.001)
            #expect(abs(left.rect(index).midY - b.y) < 0.001)
            for board in [upright, right, left] {
                let bounds = board.rect(index)
                #expect(board.index(at: CGPoint(x: bounds.midX, y: bounds.midY)) == index)
                let next = board.moving(index, .right)
                let down = board.moving(index, .down)
                #expect(board.position(next).column == min(board.position(index).column + 1, board.columns - 1))
                #expect(board.position(down).row == min(board.position(index).row + 1, board.rows - 1))
            }
        }
    }

    @Test func fastSwipeVisitsShortCrossingsInOrder() {
        let board = BoardGeometry(width: 5, height: 3, viewport: CGSize(width: 532, height: 332), displayScale: 2)
        var path: [Int] = []
        board.traverse(from: CGPoint(x: 0, y: 65), to: CGPoint(x: 532, y: 167)) { path.append($0) }
        #expect(path == [0, 1, 2, 7, 8, 9])
        #expect(board.index(at: CGPoint(x: 15.99, y: 16)) == nil)
        path.removeAll()
        board.traverse(from: CGPoint(x: 266, y: 266), to: CGPoint(x: 66, y: 66)) { path.append($0) }
        #expect(path == [6, 0])
    }

    @Test func pinchAnchorsAtFingersAndSnapsBack() {
        let board = BoardGeometry(width: 9, height: 13, viewport: portrait, displayScale: 2)
        let focus = CGPoint(x: 140, y: 200)
        let target = CGPoint(x: 150, y: 160)
        let zoom = board.zoomed(from: focus, to: target, factor: 5)
        let enlarged = BoardGeometry(width: 9, height: 13, viewport: portrait, displayScale: 2, zoom: zoom)
        #expect(enlarged.tile == 4 * board.tile)
        #expect(enlarged.index(at: target) == board.index(at: focus))
        #expect(enlarged.showing(enlarged.index(at: target)!) == zoom)
        #expect(enlarged.showing(enlarged.index(column: 8, row: 12)!) == .init())
        #expect(enlarged.zoomed(from: target, to: focus, factor: 0.2) == .init())
    }
}
