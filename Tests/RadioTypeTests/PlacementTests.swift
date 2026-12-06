import XCTest
@testable import RadioType

final class PlacementTests: XCTestCase {
    func testRealNotchFromScreenValues() {   // 14-inch MacBook Pro
        let n = notch(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
                      leftAreaWidth: 662, rightAreaWidth: 662, menuBarHeight: 32)
        XCTAssertEqual(n, Notch(rect: CGRect(x: 662, y: 950, width: 188, height: 32), isReal: true))
    }

    func testStandInNotchOnAnExternalDisplay() {
        let n = notch(screenFrame: CGRect(x: 1512, y: -200, width: 2560, height: 1440), safeAreaTop: 0,
                      leftAreaWidth: nil, rightAreaWidth: nil, menuBarHeight: 25)
        XCTAssertEqual(n, Notch(rect: CGRect(x: 2702, y: 1215, width: 180, height: 25), isReal: false))

        let hidden = notch(screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeAreaTop: 0,
                           leftAreaWidth: nil, rightAreaWidth: nil, menuBarHeight: 0)   // auto-hidden menu bar
        XCTAssertEqual(hidden.rect, CGRect(x: 870, y: 1056, width: 180, height: 24))
    }

    /// The window list measures from the top left of the main screen, y down; screens are measured from its
    /// bottom left, y up. The island goes to the screen that holds most of the window being typed in.
    func testScreenHoldingWindow() {
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)            // the main screen comes first
        let right = CGRect(x: 1512, y: -200, width: 2560, height: 1440)      // to the right, a little lower
        let above = CGRect(x: 0, y: 982, width: 1920, height: 1080)          // above the laptop
        let screens = [laptop, right, above]

        XCTAssertEqual(screenIndex(holding: CGRect(x: 100, y: 100, width: 800, height: 600), screens: screens), 0)
        XCTAssertEqual(screenIndex(holding: CGRect(x: 2000, y: 100, width: 800, height: 600), screens: screens), 1)
        XCTAssertEqual(screenIndex(holding: CGRect(x: 100, y: -900, width: 400, height: 300), screens: screens), 2)
        // 200 points on the laptop, 600 on the right-hand screen
        XCTAssertEqual(screenIndex(holding: CGRect(x: 1312, y: 100, width: 800, height: 600), screens: screens), 1)
        XCTAssertNil(screenIndex(holding: CGRect(x: 10_000, y: 0, width: 100, height: 100), screens: screens))
        XCTAssertNil(screenIndex(holding: CGRect(x: 100, y: 100, width: 800, height: 600), screens: []))
    }

    func testWingWidth() {
        XCTAssertEqual(wingWidth(labelWidth: 0, notchWidth: 188), 51)   // no label: as wide as the voice bars need
        XCTAssertEqual(wingWidth(labelWidth: 60, notchWidth: 188), 106)
        XCTAssertEqual(wingWidth(labelWidth: 99.2, notchWidth: 188), 146)
        XCTAssertEqual(wingWidth(labelWidth: 400, notchWidth: 188), 218)   // (640 − 16 − 188) / 2
        // The right wing's text (the version of the update reminder) widens both wings when it needs more.
        XCTAssertEqual(wingWidth(labelWidth: 40, notchWidth: 188, trailingWidth: 30), 86)
        XCTAssertEqual(wingWidth(labelWidth: 40, notchWidth: 188, trailingWidth: 70.4), 97)
    }

    func testIslandPathBoundsAndShape() {
        let p = islandPath(width: 448, height: 32, radius: 12, shoulder: 8, centerX: 320, top: 32)
        XCTAssertEqual(p.boundingBoxOfPath, CGRect(x: 88, y: 0, width: 464, height: 32))
        XCTAssertTrue(p.contains(CGPoint(x: 320, y: 16)))
        XCTAssertFalse(p.contains(CGPoint(x: 97, y: 1)))    // the rounded bottom-left corner is cut away
        XCTAssertFalse(p.contains(CGPoint(x: 89, y: 25)))   // below the shoulder's curve
    }

    func testIslandPathKeepsItsElementSequence() {
        func kinds(_ p: CGPath) -> [CGPathElementType] {
            var k: [CGPathElementType] = []
            p.applyWithBlock { k.append($0.pointee.type) }
            return k
        }
        let closed = islandPath(width: 186, height: 31, radius: 8, shoulder: 0, centerX: 320, top: 32)
        let open = islandPath(width: 448, height: 32, radius: 12, shoulder: 8, centerX: 320, top: 32)
        let flat = islandPath(width: 180, height: 0, radius: 10, shoulder: 8, centerX: 320, top: 24)
        XCTAssertEqual(kinds(closed), kinds(open))
        XCTAssertEqual(kinds(flat), kinds(open))
    }
}
