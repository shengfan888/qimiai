import Foundation
import Testing
import WorkbenchAPI

@Suite struct DesktopAPICompatibilityTests {
    @Test func recursiveJsonValuePreservesNullBooleanAndInt64InGeneratedDTO() throws {
        let bytes = Data(#"{"object":{"nested":[null,true,false,9223372036854775807,1.25,"字串"]},"empty":{},"null":null}"#.utf8)
        let value = try JSONDecoder().decode(Components.Schemas.JsonValue.self, from: bytes)
        guard case .object(let object) = value, case .object(let inner) = object["object"], case .array(let array) = inner["nested"] else { Issue.record("Recursive object/array shape lost"); return }
        #expect(array == [.null, .boolean(true), .boolean(false), .integer(Int64.max), .number(1.25), .string("字串")])
        #expect(try JSONDecoder().decode(Components.Schemas.JsonValue.self, from: JSONEncoder().encode(value)) == value)
        // This payload is the actual generated additionalProperties consumer that
        // failed to compile, not a second handwritten surrogate response model.
        let encoding = try JSONDecoder().decode(Components.Schemas.CaptureTrackOutput.encodingPayload.self, from: bytes)
        #expect(encoding.additionalProperties["object"] == object["object"])
        let back = try JSONDecoder().decode(Components.Schemas.CaptureTrackOutput.encodingPayload.self, from: JSONEncoder().encode(encoding))
        #expect(back == encoding)
    }
}
