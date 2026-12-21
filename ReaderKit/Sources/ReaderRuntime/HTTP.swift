import Foundation
import ReaderCore

public struct HTTPRequestSpec: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        self.url = url; self.method = method; self.headers = headers; self.body = body
    }
}

public struct HTTPResult: Sendable {
    public var status: Int
    public var url: URL
    public var headers: [String: String]     // lower-cased names
    public var data: Data
    public init(status: Int, url: URL, headers: [String: String] = [:], data: Data) {
        self.status = status; self.url = url; self.headers = headers; self.data = data
    }
}

/// The only way extension traffic leaves the app. `allowedHost` is re-checked on every redirect.
public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequestSpec,
              allowedHost: @escaping @Sendable (String) -> Bool,
              maxBytes: Int) async throws -> HTTPResult
}

public final class URLSessionHTTPClient: HTTPClient {
    public static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private let verification: VerificationStore

    public init(verification: VerificationStore = .shared) { self.verification = verification }

    public func send(_ request: HTTPRequestSpec,
                     allowedHost: @escaping @Sendable (String) -> Bool,
                     maxBytes: Int) async throws -> HTTPResult {
        guard request.url.scheme == "https", let host = request.url.host, allowedHost(host) else {
            throw SourceError.domainNotAllowed(request.url.host ?? request.url.absoluteString)
        }
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        if urlRequest.value(forHTTPHeaderField: "User-Agent") == nil {
            urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        }
        // A site's clearance cookie only works for the browser identity that earned it, so once the person
        // has verified a site, every request to it presents that exact User-Agent.
        if let verified = verification.userAgent(forHost: host) {
            urlRequest.setValue(verified, forHTTPHeaderField: "User-Agent")
        }
        Self.mergeStoredCookies(into: &urlRequest)
        let delegate = FetchDelegate(allowedHost: allowedHost, maxBytes: maxBytes)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            session.dataTask(with: urlRequest).resume()
        }
    }
}

extension URLSessionHTTPClient {
    /// When a script sets its own `Cookie` header, URLSession may skip the cookies the app has stored (the
    /// verification cookie among them). Append the stored ones that the script did not set itself.
    static func mergeStoredCookies(into request: inout URLRequest) {
        guard let existing = request.value(forHTTPHeaderField: "Cookie"), !existing.isEmpty,
              let url = request.url,
              let stored = HTTPCookieStorage.shared.cookies(for: url), !stored.isEmpty else { return }
        var names = Set(existing.split(separator: ";").compactMap { part -> String? in
            part.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) }
        })
        var parts = [existing.trimmingCharacters(in: CharacterSet(charactersIn: "; "))]
        for cookie in stored where !names.contains(cookie.name) {
            parts.append("\(cookie.name)=\(cookie.value)")
            names.insert(cookie.name)
        }
        request.setValue(parts.joined(separator: "; "), forHTTPHeaderField: "Cookie")
    }
}

private final class FetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let allowedHost: @Sendable (String) -> Bool
    let maxBytes: Int
    var continuation: CheckedContinuation<HTTPResult, Error>?
    private var received = Data()
    private var blockedHost: String?
    private var tooLarge = false

    init(allowedHost: @escaping @Sendable (String) -> Bool, maxBytes: Int) {
        self.allowedHost = allowedHost
        self.maxBytes = maxBytes
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, url.scheme == "https", let host = url.host, allowedHost(host) {
            completionHandler(request)
        } else {
            blockedHost = request.url?.host ?? "unknown"
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received.append(data)
        if received.count > maxBytes {
            tooLarge = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let blockedHost { continuation.resume(throwing: SourceError.domainNotAllowed(blockedHost)); return }
        if tooLarge { continuation.resume(throwing: SourceError.network("The response was too large.")); return }
        if let error { continuation.resume(throwing: SourceError.network(error.localizedDescription)); return }
        guard let http = task.response as? HTTPURLResponse, let url = http.url else {
            continuation.resume(throwing: SourceError.network("No response from the server.")); return
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        continuation.resume(returning: HTTPResult(status: http.statusCode, url: url, headers: headers, data: received))
    }
}
