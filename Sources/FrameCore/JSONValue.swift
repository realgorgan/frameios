import Foundation

public enum JSONValue: Codable, Equatable, Hashable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null
    public var object: [String: JSONValue]? { if case .object(let x) = self { return x }; return nil }
    public var array: [JSONValue]? { if case .array(let x) = self { return x }; return nil }
    public var string: String? { if case .string(let x) = self { return x }; return nil }
    public var double: Double? { if case .number(let x) = self { return x }; return nil }
    public var int: Int? { double.flatMap { $0.isFinite && $0 >= Double(Int.min) && $0 < Double(Int.max) ? Int($0) : nil } }
    public var bool: Bool? { if case .bool(let x) = self { return x }; return nil }
    public var foundation: Any {
        switch self {
        case .object(let x): return x.mapValues(\.foundation)
        case .array(let x): return x.map(\.foundation)
        case .string(let x): return x
        case .number(let x): return x
        case .bool(let x): return x
        case .null: return NSNull()
        }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([String: JSONValue].self) { self = .object(x) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
}

public extension Movie {
    var cloudItem: JSONValue {
        .object(["id": .number(Double(id)), "type": .string(mediaType), "title": .string(title),
                 "description": .string(overview ?? ""), "poster": .string(poster_path ?? ""),
                 "backdrop": .string(backdrop_path ?? ""), "year": .string(year), "rating": .number(vote_average ?? 0),
                 "genres": .array(genres.map(JSONValue.string)), "cast": .array(cast.map(JSONValue.string)), "certification": .string(certification ?? ""),
                 "runtime": runtime.map { .number(Double($0)) } ?? .null,
                 "episodeTitle": episodeTitle.map(JSONValue.string) ?? .null, "episodeCount": episodeCount.map { .number(Double($0)) } ?? .null])
    }
    static func cloud(_ value: JSONValue) -> Movie? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(Movie.self, from: data)
    }
}
