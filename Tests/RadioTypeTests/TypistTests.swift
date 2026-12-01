import XCTest
@testable import RadioType

final class TypistTests: XCTestCase {
    func testSanitizeRemovesNewlinesAndControls() {
        XCTAssertEqual(sanitize("rm -rf x\nls\r\n\ttwo\u{1B}[0m"), "rm -rf x ls two [0m")
        XCTAssertEqual(sanitize("  \n "), "")
        XCTAssertEqual(sanitize("caf\u{00E9} \u{1F600}"), "caf\u{00E9} \u{1F600}")
    }

    func testSanitizeKeepsJoiners() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"   // ZWJ emoji sequence
        XCTAssertEqual(sanitize(family), family)
        let persian = "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}"   // with ZWNJ
        XCTAssertEqual(sanitize(persian), persian)
    }

    /// Other line breaks, DEL, C1 controls, and the private-use characters that AppKit reads as
    /// function keys (U+F728 is NSDeleteFunctionKey).
    func testSanitizeBlanksOtherLineBreaksControlsAndFunctionKeys() {
        for scalar in ["\u{0085}", "\u{2028}", "\u{2029}", "\u{007F}", "\u{0080}", "\u{F728}"] {
            XCTAssertEqual(sanitize("a" + scalar + "b"), "a b", scalar.unicodeScalars.first!.debugDescription)
        }
    }

    /// A trailing space keeps back-to-back dictations apart; before a Return it would end the message in a space.
    func testTextToTypeEndsInASpaceUnlessReturnFollows() {
        XCTAssertEqual(textToType("hi there", pressReturn: false), "hi there ")
        XCTAssertEqual(textToType("hi there", pressReturn: true), "hi there")
    }

    /// Only the setting presses Return: a newline that Whisper writes is still a space.
    func testTextToTypeNeverKeepsNewlines() {
        XCTAssertEqual(textToType("ls\nrm x\n", pressReturn: true), "ls rm x")
    }

    func testTextToTypeEmptyStaysEmpty() {
        XCTAssertEqual(textToType(" \n ", pressReturn: true), "")
        XCTAssertEqual(textToType("", pressReturn: false), "")
    }

    func testChunksNeverSplitSurrogatePairs() {
        let text = String(repeating: "a", count: 19) + "\u{1F600}" + "b"   // emoji straddles unit 20
        let c = chunks(of: text)
        XCTAssertEqual(c.map(\.count), [19, 3])
        XCTAssertEqual(c.flatMap { $0 }, Array(text.utf16))
    }

    /// An empty chunk would post a bare key press: virtual key 0, the A key, so a stray "a" would be typed.
    /// A scalar longer than the limit gets a chunk of its own instead.
    func testChunksAreNeverEmpty() {
        XCTAssertEqual(chunks(of: "\u{1F600}b", limit: 1), [[0xD83D, 0xDE00], [0x62]])
    }

    func testChunksRespectLimit() {
        XCTAssertEqual(chunks(of: String(repeating: "x", count: 45)).map(\.count), [20, 20, 5])
        XCTAssertEqual(chunks(of: ""), [])
    }
}
