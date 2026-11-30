// swift-openapi-generator 1.14.4 skips an anyOf component containing a standalone
// {type: null}, while still emitting references to that component. The authoritative
// OAS 3.1 schema is recursive JSON. Supply only the missing component; do not edit
// generated output or loosen structured response DTOs. Remove this compatibility
// type when the pinned generator can generate JsonValue itself.
import Foundation

extension Components.Schemas {
    public indirect enum JsonValue: Codable, Hashable, Sendable {
        case string(String), integer(Int64), number(Double), boolean(Bool)
        case array([JsonValue]), object([String: JsonValue]), null
        public init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let decoded = try? value.decode(Bool.self) { self = .boolean(decoded) }
            else if let decoded = try? value.decode(Int64.self) { self = .integer(decoded) }
            else if let decoded = try? value.decode(Double.self) { self = .number(decoded) }
            else if let decoded = try? value.decode(String.self) { self = .string(decoded) }
            else if let decoded = try? value.decode([JsonValue].self) { self = .array(decoded) }
            else { self = .object(try value.decode([String: JsonValue].self)) }
        }
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .string(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .boolean(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }
    }
}
