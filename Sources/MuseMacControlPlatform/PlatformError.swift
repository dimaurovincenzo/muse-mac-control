import Foundation

public enum PlatformError: Error, Equatable, Sendable {
    case permissionDenied(String)
    case unsupportedFormat(String)
    case invalidParams(String)
    case notFound(String)
    case sessionLimit(String)
    case failed(String)
    case timedOut
    case staleRef(String)
    case attributeUnsupported(String)
    case actionUnsupported(String)
    case cannotComplete(String)
    case invalidElement(String)
    case apiDisabled
    case noValue(String)
    case illegalArgument(String)
    case notImplemented(String)
    case notificationUnsupported(String)
    case notificationAlreadyRegistered(String)
    case notificationNotRegistered(String)
    case parameterizedAttributeUnsupported(String)
    case notEnoughPrecision(String)
    case accessibilityTimeout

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
        case .sessionLimit(let detail):
            return "session_limit: \(detail)"
        case .failed(let detail):
            return "failed: \(detail)"
        case .timedOut:
            return "timeout: command exceeded the time limit"
        case .staleRef(let ref):
            return "stale_ref: \(ref)"
        case .attributeUnsupported(let detail):
            return "attribute_unsupported: \(detail)"
        case .actionUnsupported(let detail):
            return "action_unsupported: \(detail)"
        case .cannotComplete(let detail):
            return "cannot_complete: \(detail)"
        case .invalidElement(let detail):
            return "invalid_element: \(detail)"
        case .apiDisabled:
            return "api_disabled: permission_denied: accessibility"
        case .noValue(let detail):
            return "no_value: \(detail)"
        case .illegalArgument(let detail):
            return "illegal_argument: \(detail)"
        case .notImplemented(let detail):
            return "not_implemented: \(detail)"
        case .notificationUnsupported(let detail):
            return "notification_unsupported: \(detail)"
        case .notificationAlreadyRegistered(let detail):
            return "notification_already_registered: \(detail)"
        case .notificationNotRegistered(let detail):
            return "notification_not_registered: \(detail)"
        case .parameterizedAttributeUnsupported(let detail):
            return "parameterized_attribute_unsupported: \(detail)"
        case .notEnoughPrecision(let detail):
            return "not_enough_precision: \(detail)"
        case .accessibilityTimeout:
            return "timeout: accessibility request exceeded the deadline"
        }
    }
}
