import Foundation

// Run against the app decoder directly, without linking the playback engine.
@main
enum LenientNumberTests {
    private struct Sample: Decodable {
        let integer: Int?
        let number: Double?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: AnyKey.self)
            integer = fields.int(AnyKey("value"))
            number = fields.double(AnyKey("value"))
        }
    }

    static func main() throws {
        for input in ["1e100", "-1e100", "9223372036854775808", "\"NaN\"", "\"Infinity\"", "\"1e999\""] {
            let sample = try decode(input)
            precondition(sample.integer == nil)
            if input.hasPrefix("\"") { precondition(sample.number == nil) }
        }
        let fraction = try decode("-3.75")
        precondition(fraction.integer == -3 && fraction.number == -3.75)
    }

    private static func decode(_ input: String) throws -> Sample {
        try JSONDecoder().decode(Sample.self, from: Data("{\"value\":\(input)}".utf8))
    }
}
