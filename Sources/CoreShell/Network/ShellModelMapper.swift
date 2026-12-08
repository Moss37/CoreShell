import Foundation

// MARK: - 映射策略配置

public struct ShellMappingStrategy: Sendable {
    public enum KeyStrategy: Sendable {
        case useDefaultKeys
        case snakeCase
    }

    public enum DateStrategy: Sendable {
        case deferredToDate
        case secondsSince1970
        case millisecondsSince1970
        case iso8601
    }

    public let keyStrategy: KeyStrategy
    public let dateStrategy: DateStrategy

    public init(
        keyStrategy: KeyStrategy = .useDefaultKeys,
        dateStrategy: DateStrategy = .secondsSince1970
    ) {
        self.keyStrategy = keyStrategy
        self.dateStrategy = dateStrategy
    }

    public static let `default` = ShellMappingStrategy()
    public static let snakeCase = ShellMappingStrategy(keyStrategy: .snakeCase)
}

// MARK: - 泛型字典/JSON 模型转换引擎

public enum ShellModelMapper {

    // MARK: Dictionary -> Model

    public static func decode<T: Decodable>(
        _ type: T.Type = T.self,
        from dictionary: [String: Any],
        strategy: ShellMappingStrategy = .default
    ) throws -> T {
        let sanitized = sanitizeForJSON(dictionary, dateStrategy: strategy.dateStrategy)
        guard JSONSerialization.isValidJSONObject(sanitized) else {
            throw ShellError.decoding(underlying: "Dictionary contains non-JSON-serializable values")
        }
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: sanitized, options: [])
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
        return try decode(type, from: data, strategy: strategy)
    }

    // MARK: Array of Dictionaries -> [Model]

    public static func decodeArray<T: Decodable>(
        _ type: T.Type = T.self,
        from array: [[String: Any]],
        strategy: ShellMappingStrategy = .default
    ) throws -> [T] {
        let sanitized = array.map { sanitizeForJSON($0, dateStrategy: strategy.dateStrategy) }
        guard JSONSerialization.isValidJSONObject(sanitized) else {
            throw ShellError.decoding(underlying: "Array contains non-JSON-serializable values")
        }
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: sanitized, options: [])
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
        return try decode([T].self, from: data, strategy: strategy)
    }

    // MARK: JSON String / Data -> Model

    public static func decode<T: Decodable>(
        _ type: T.Type = T.self,
        from jsonString: String,
        strategy: ShellMappingStrategy = .default
    ) throws -> T {
        guard let data = jsonString.data(using: .utf8) else {
            throw ShellError.decoding(underlying: "Invalid UTF-8 JSON string")
        }
        return try decode(type, from: data, strategy: strategy)
    }

    public static func decode<T: Decodable>(
        _ type: T.Type = T.self,
        from data: Data,
        strategy: ShellMappingStrategy = .default
    ) throws -> T {
        let decoder = makeDecoder(strategy: strategy)
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
    }

    // MARK: Model -> Dictionary / JSON String

    public static func encodeToDictionary<T: Encodable>(
        _ value: T,
        strategy: ShellMappingStrategy = .default
    ) throws -> [String: Any] {
        let data = try encodeToData(value, strategy: strategy)
        let object = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dictionary = object as? [String: Any] else {
            throw ShellError.decoding(underlying: "Encoded JSON root is not a dictionary")
        }
        return dictionary
    }

    public static func encodeToDictionaryArray<T: Encodable>(
        _ values: [T],
        strategy: ShellMappingStrategy = .default
    ) throws -> [[String: Any]] {
        let data = try encodeToData(values, strategy: strategy)
        let object = try JSONSerialization.jsonObject(with: data, options: [])
        guard let array = object as? [[String: Any]] else {
            throw ShellError.decoding(underlying: "Encoded JSON root is not an array of dictionaries")
        }
        return array
    }

    public static func encodeToJSONString<T: Encodable>(
        _ value: T,
        prettyPrinted: Bool = false,
        strategy: ShellMappingStrategy = .default
    ) throws -> String {
        let data = try encodeToData(value, prettyPrinted: prettyPrinted, strategy: strategy)
        guard let string = String(data: data, encoding: .utf8) else {
            throw ShellError.decoding(underlying: "Unable to encode JSON data as UTF-8 string")
        }
        return string
    }

    public static func encodeToData<T: Encodable>(
        _ value: T,
        prettyPrinted: Bool = false,
        strategy: ShellMappingStrategy = .default
    ) throws -> Data {
        let encoder = makeEncoder(prettyPrinted: prettyPrinted, strategy: strategy)
        do {
            return try encoder.encode(value)
        } catch {
            throw ShellError.decoding(underlying: error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private static func makeDecoder(strategy: ShellMappingStrategy) -> JSONDecoder {
        let decoder = JSONDecoder()
        switch strategy.keyStrategy {
        case .useDefaultKeys:
            decoder.keyDecodingStrategy = .useDefaultKeys
        case .snakeCase:
            decoder.keyDecodingStrategy = .convertFromSnakeCase
        }
        switch strategy.dateStrategy {
        case .deferredToDate:
            decoder.dateDecodingStrategy = .deferredToDate
        case .secondsSince1970:
            decoder.dateDecodingStrategy = .secondsSince1970
        case .millisecondsSince1970:
            decoder.dateDecodingStrategy = .millisecondsSince1970
        case .iso8601:
            decoder.dateDecodingStrategy = .iso8601
        }
        return decoder
    }

    private static func makeEncoder(prettyPrinted: Bool, strategy: ShellMappingStrategy) -> JSONEncoder {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        switch strategy.keyStrategy {
        case .useDefaultKeys:
            encoder.keyEncodingStrategy = .useDefaultKeys
        case .snakeCase:
            encoder.keyEncodingStrategy = .convertToSnakeCase
        }
        switch strategy.dateStrategy {
        case .deferredToDate:
            encoder.dateEncodingStrategy = .deferredToDate
        case .secondsSince1970:
            encoder.dateEncodingStrategy = .secondsSince1970
        case .millisecondsSince1970:
            encoder.dateEncodingStrategy = .millisecondsSince1970
        case .iso8601:
            encoder.dateEncodingStrategy = .iso8601
        }
        return encoder
    }

    /// 递归归一化字典中的 Date / Data / URL，使 Plist 字典与普通字典均可无缝转模型
    private static func sanitizeForJSON(_ value: Any, dateStrategy: ShellMappingStrategy.DateStrategy) -> Any {
        switch value {
        case let dict as [String: Any]:
            var result: [String: Any] = [:]
            result.reserveCapacity(dict.count)
            for (k, v) in dict {
                result[k] = sanitizeForJSON(v, dateStrategy: dateStrategy)
            }
            return result
        case let array as [Any]:
            return array.map { sanitizeForJSON($0, dateStrategy: dateStrategy) }
        case let date as Date:
            switch dateStrategy {
            case .deferredToDate:
                return date.timeIntervalSinceReferenceDate
            case .secondsSince1970:
                return date.timeIntervalSince1970
            case .millisecondsSince1970:
                return date.timeIntervalSince1970 * 1000
            case .iso8601:
                return ISO8601DateFormatter().string(from: date)
            }
        case let data as Data:
            return data.base64EncodedString()
        case let url as URL:
            return url.absoluteString
        default:
            return value
        }
    }
}

// MARK: - 便捷模型协议（替代 HandyJSON）

public protocol ShellMappable: Codable, Sendable {}

public extension ShellMappable {
    static func from(dictionary: [String: Any], strategy: ShellMappingStrategy = .default) throws -> Self {
        try ShellModelMapper.decode(Self.self, from: dictionary, strategy: strategy)
    }

    static func from(array: [[String: Any]], strategy: ShellMappingStrategy = .default) throws -> [Self] {
        try ShellModelMapper.decodeArray(Self.self, from: array, strategy: strategy)
    }

    static func from(jsonString: String, strategy: ShellMappingStrategy = .default) throws -> Self {
        try ShellModelMapper.decode(Self.self, from: jsonString, strategy: strategy)
    }

    static func from(data: Data, strategy: ShellMappingStrategy = .default) throws -> Self {
        try ShellModelMapper.decode(Self.self, from: data, strategy: strategy)
    }

    func toDictionary(strategy: ShellMappingStrategy = .default) throws -> [String: Any] {
        try ShellModelMapper.encodeToDictionary(self, strategy: strategy)
    }

    func toJSONString(prettyPrinted: Bool = false, strategy: ShellMappingStrategy = .default) throws -> String {
        try ShellModelMapper.encodeToJSONString(self, prettyPrinted: prettyPrinted, strategy: strategy)
    }
}

// MARK: - 弱类型容错属性包装器（兼容后端字符串/数字/布尔混传）

public protocol ShellLosslessConvertible: Codable, Sendable {
    static func losslessDecode(from container: SingleValueDecodingContainer) throws -> Self
}

extension String: ShellLosslessConvertible {
    public static func losslessDecode(from container: SingleValueDecodingContainer) throws -> String {
        if let value = try? container.decode(String.self) { return value }
        if let value = try? container.decode(Int.self) { return String(value) }
        if let value = try? container.decode(Double.self) { return String(value) }
        if let value = try? container.decode(Bool.self) { return value ? "true" : "false" }
        throw DecodingError.typeMismatch(String.self, .init(codingPath: container.codingPath, debugDescription: "Cannot convert to String"))
    }
}

extension Int: ShellLosslessConvertible {
    public static func losslessDecode(from container: SingleValueDecodingContainer) throws -> Int {
        if let value = try? container.decode(Int.self) { return value }
        if let value = try? container.decode(String.self), let parsed = Int(value) { return parsed }
        if let value = try? container.decode(Double.self) { return Int(value) }
        if let value = try? container.decode(Bool.self) { return value ? 1 : 0 }
        throw DecodingError.typeMismatch(Int.self, .init(codingPath: container.codingPath, debugDescription: "Cannot convert to Int"))
    }
}

extension Double: ShellLosslessConvertible {
    public static func losslessDecode(from container: SingleValueDecodingContainer) throws -> Double {
        if let value = try? container.decode(Double.self) { return value }
        if let value = try? container.decode(String.self), let parsed = Double(value) { return parsed }
        if let value = try? container.decode(Int.self) { return Double(value) }
        throw DecodingError.typeMismatch(Double.self, .init(codingPath: container.codingPath, debugDescription: "Cannot convert to Double"))
    }
}

extension Bool: ShellLosslessConvertible {
    public static func losslessDecode(from container: SingleValueDecodingContainer) throws -> Bool {
        if let value = try? container.decode(Bool.self) { return value }
        if let value = try? container.decode(Int.self) { return value != 0 }
        if let value = try? container.decode(String.self) {
            switch value.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: break
            }
        }
        throw DecodingError.typeMismatch(Bool.self, .init(codingPath: container.codingPath, debugDescription: "Cannot convert to Bool"))
    }
}

@propertyWrapper
public struct ShellLossless<Value: ShellLosslessConvertible>: Codable, Equatable, Sendable where Value: Equatable {
    public var wrappedValue: Value

    public init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.wrappedValue = try Value.losslessDecode(from: container)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}
