import XCTest
@testable import GlassCore

final class SubtitleFileParserTests: XCTestCase {
    func testParsesSRTWithTagsAndCRLF() {
        let srt = "\u{FEFF}1\r\n00:00:01,500 --> 00:00:04,250\r\n<i>Hello</i> world!\r\nSecond line\r\n\r\n2\r\n00:01:00,000 --> 00:01:03,000\r\n{\\an8}Top sign\r\n"
        let lines = SubtitleFileParser.parse(srt)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], FilterLine(1.5, 4.25, "Hello world!\nSecond line"))
        XCTAssertEqual(lines[1], FilterLine(60.0, 63.0, "Top sign"))
    }

    func testParsesWebVTTWithHeadersNotesAndCueSettings() {
        let vtt = """
        WEBVTT

        NOTE
        This note block should be ignored

        STYLE
        ::cue { color: white; }

        00:05.000 --> 00:08.500 align:center position:50%
        First WebVTT cue

        01:02:03.250 --> 01:02:06.000
        Second WebVTT cue
        """
        let lines = SubtitleFileParser.parse(vtt)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], FilterLine(5.0, 8.5, "First WebVTT cue"))
        XCTAssertEqual(lines[1], FilterLine(3723.25, 3726.0, "Second WebVTT cue"))
    }

    func testFormattingAloneDoesNotCountAsUsableText() {
        XCTAssertTrue(SubtitleFileParser.parse("00:01.000 --> 00:03.000\n<i> </i>").isEmpty)
        XCTAssertTrue(SubtitleFileParser.parse("0::01 --> 00:03.000\nHello").isEmpty)
    }

    func testIgnoresMalformedTimestampsAndEmptyInput() {
        XCTAssertTrue(SubtitleFileParser.parse("").isEmpty)
        let malformed = "1\n00:05:00,000 --> 00:04:00,000\nReversed\n\n2\nbad --> line\nSkip\n"
        XCTAssertTrue(SubtitleFileParser.parse(malformed).isEmpty)
    }
}
