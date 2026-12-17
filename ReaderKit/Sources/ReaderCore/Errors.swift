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
