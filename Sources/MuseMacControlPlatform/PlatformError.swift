import Foundation

public enum PlatformError: Error, Equatable, Sendable {
    case permissionDenied(String)
    case unsupportedFormat(String)
    case invalidParams(String)
    case notFound(String)
    case failed(String)
    case timedOut

    public var message: String {
        switch self {
        case .permissionDenied(let kind):
            return "permission_denied: \(kind)"
        case .unsupportedFormat(let format):
            return "unsupported_format: \(format)"
        case .invalidParams(let detail):
            return "invalid_params: \(detail)"
        case .notFound(let what):
            return "not_found: \(what)"
        case .failed(let detail):
            return "failed: \(detail)"
        case .timedOut:
            return "timeout: command exceeded the time limit"
        }
    }
}
