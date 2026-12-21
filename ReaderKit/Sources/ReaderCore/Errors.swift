import Foundation

public enum SourceError: Error, Sendable, Equatable {
    case timeout
    case notEnabled
    case domainNotAllowed(String)
    case challengeRequired(URL)
    case network(String)
    case parse(String)
    case runtime(String)
    case unsupported(String)
}

extension SourceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .timeout: return "The source took too long to respond."
        case .notEnabled: return "This source is not enabled."
        case .domainNotAllowed(let host): return "Blocked a request to \(host), which the extension did not declare."
        case .challengeRequired: return "This site needs a quick browser check. Open Verify Access for the source to continue."
        case .network(let m), .parse(let m), .runtime(let m), .unsupported(let m): return m
        }
    }
}
