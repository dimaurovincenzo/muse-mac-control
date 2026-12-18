import Foundation

public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var object: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var int: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try convert(object)
    }

    public func jsonData(pretty: Bool = false) throws -> Data {
        let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : []
        return try JSONSerialization.data(withJSONObject: foundationObject(), options: options)
    }

    public func jsonText(pretty: Bool = false) throws -> String {
        let data = try jsonData(pretty: pretty)
        return String(decoding: data, as: UTF8.self)
    }

    private func foundationObject() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .array(let values):
            return values.map { $0.foundationObject() }
        case .object(let fields):
            return fields.mapValues { $0.foundationObject() }
        }
    }

    private static func convert(_ any: Any) throws -> JSONValue {
        if any is NSNull { return .null }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            if CFNumberIsFloatType(number) {
                return .double(number.doubleValue)
            }
            return .int(number.intValue)
        }
        if let string = any as? String { return .string(string) }
        if let array = any as? [Any] {
            return .array(try array.map { try convert($0) })
        }
        if let object = any as? [String: Any] {
            var fields: [String: JSONValue] = [:]
            for (key, value) in object {
                fields[key] = try convert(value)
            }
            return .object(fields)
        }
        throw JSONError.unsupported
    }
}

public enum JSONError: Error, Equatable {
    case unsupported
    case malformed
}
