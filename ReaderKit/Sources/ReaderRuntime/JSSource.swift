import Foundation
import JavaScriptCore
import ReaderCore

/// Best-effort hard stop for runaway scripts. `JSContextGroupSetExecutionTimeLimit` is exported by
/// JavaScriptCore but declared in a private header, so it is resolved at runtime; if it is missing
/// the Swift-side watchdog still keeps the UI responsive (the stuck context is abandoned).
enum ExecutionLimit {
    typealias Callback = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    typealias Setter = @convention(c) (JSContextGroupRef?, Double, Callback?, UnsafeMutableRawPointer?) -> Void

    static func install(on context: JSContext, seconds: Double) -> Bool {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "JSContextGroupSetExecutionTimeLimit") else { return false }
        let setter = unsafeBitCast(symbol, to: Setter.self)
        let group = JSContextGetGroup(context.jsGlobalContextRef)
        setter(group, seconds, { _, _ in true }, nil)
        return true
    }
}

/// Performs one HTTP request on behalf of a script. Receives the request as JSON and returns the response as JSON.
/// The runtime supplies this closure; it is where domains, redirects, size and rate limits are enforced.
typealias FetchHandler = @Sendable (String) async throws -> String

/// One extension = one JSVirtualMachine + JSContext on its own serial queue. A hung source cannot
/// block another source, and the main thread never touches JavaScript.
final class JSSource: @unchecked Sendable {
    let manifest: SourceManifest
    private let queue: DispatchQueue
    private let context: JSContext
    private let arena = HTMLArena()
    private let lock = NSLock()
    private var _poisoned = false
    private(set) var hasExecutionLimit = false
    private let fetchHandler: FetchHandler?
    private var completions: [Int: (Result<String, SourceError>) -> Void] = [:]
    private var nextCallId = 1

    var poisoned: Bool { lock.lock(); defer { lock.unlock() }; return _poisoned }
    private func poison() { lock.lock(); _poisoned = true; lock.unlock() }

    init(manifest: SourceManifest, executionLimit: TimeInterval, fetch: FetchHandler? = nil) throws {
        self.manifest = manifest
        self.fetchHandler = fetch
        self.queue = DispatchQueue(label: "reader.js.\(manifest.id)")
        guard let ctx = JSContext(virtualMachine: JSVirtualMachine()) else {
            throw SourceError.runtime("Could not create a script context.")
        }
        self.context = ctx
        ctx.name = manifest.id
        ctx.exceptionHandler = { context, exception in context?.exception = exception }
        installBridge()
        hasExecutionLimit = ExecutionLimit.install(on: ctx, seconds: executionLimit)
    }

    // MARK: Async API (everything runs on this source's queue, under a watchdog)

    func boot(script: String, timeout: TimeInterval) async throws {
        try await run(timeout: timeout) {
            try self.evaluate(Self.prelude, name: "prelude.js")
            let paperback = self.manifest.engine == .paperback
            if paperback {
                try self.evaluate(PaperbackCheerio.script, name: "cheerio.js")
                try self.evaluate(PaperbackShim.before, name: "shim.js")
            }
            try self.evaluate(script, name: "source.js")
            if paperback {
                let bundleId = self.manifest.capabilities.first { $0.hasPrefix("paperback-id:") }
                    .map { String($0.dropFirst("paperback-id:".count)) } ?? ""
                try self.evaluate(PaperbackShim.after(bundleId: bundleId), name: "shim-after.js")
            }
        }
    }

    func call(_ method: String, _ args: [Any], timeout: TimeInterval) async throws -> Data {
        try await run(timeout: timeout) { try self.invokeSync(method, args) }
    }

    func has(_ method: String, timeout: TimeInterval) async throws -> Bool {
        try await run(timeout: timeout) {
            self.context.objectForKeyedSubscript("__has")?.call(withArguments: [method])?.toBool() ?? false
        }
    }

    /// For scripts that do their own (async) networking through `host.fetch`: calls `source[method](...args)`,
    /// waits for the returned promise, and returns its JSON. One watchdog covers the whole call.
    func callAsync(_ method: String, _ args: [Any], timeout: TimeInterval) async throws -> Data {
        if poisoned { throw SourceError.timeout }
        guard JSONSerialization.isValidJSONObject(args) else {
            throw SourceError.runtime("Arguments for \(method) cannot be passed to the script.")
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            let id = register { result in
                guard once.take() else { return }
                switch result {
                case .success(let text): continuation.resume(returning: Data(text.utf8))
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
            queue.async {
                self.context.exception = nil
                self.context.objectForKeyedSubscript("__invokeAsync")?.call(withArguments: [id, method, json])
                if let exception = self.context.exception {
                    self.context.exception = nil
                    self.complete(id, .failure(.runtime(Self.describe(exception))))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.take() {
                    self.poison()
                    self.forget(id)
                    continuation.resume(throwing: SourceError.timeout)
                }
            }
        }
    }

    private func register(_ completion: @escaping (Result<String, SourceError>) -> Void) -> Int {
        lock.lock(); defer { lock.unlock() }
        let id = nextCallId
        nextCallId += 1
        completions[id] = completion
        return id
    }

    private func forget(_ id: Int) { lock.lock(); completions[id] = nil; lock.unlock() }

    fileprivate func complete(_ id: Int, _ result: Result<String, SourceError>) {
        lock.lock(); let completion = completions.removeValue(forKey: id); lock.unlock()
        completion?(result)
    }

    private func settleFetch(_ token: Int, ok: Bool, payload: String) {
        context.exception = nil
        context.objectForKeyedSubscript("__fetchSettled")?.call(withArguments: [token, ok, payload])
        context.exception = nil
    }

    private func run<T: Sendable>(timeout: TimeInterval, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        if poisoned { throw SourceError.timeout }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            queue.async {
                do {
                    let value = try work()
                    if once.take() { continuation.resume(returning: value) }
                } catch {
                    if once.take() {
                        // The execution limit surfaces as a script exception; report it as a timeout.
                        if case SourceError.runtime(let message) = error, message.contains("terminated") {
                            self.poison()
                            continuation.resume(throwing: SourceError.timeout)
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.take() {
                    self.poison()           // the queue may still be spinning; never reuse this context
                    continuation.resume(throwing: SourceError.timeout)
                }
            }
        }
    }

    // MARK: Synchronous (queue only)

    private func evaluate(_ code: String, name: String) throws {
        context.exception = nil
        context.evaluateScript(code, withSourceURL: URL(string: "reader-ext://\(manifest.id)/\(name)"))
        if let exception = context.exception {
            context.exception = nil
            throw SourceError.runtime(Self.describe(exception))
        }
    }

    private func invokeSync(_ method: String, _ args: [Any]) throws -> Data {
        defer { arena.reset() }
        guard JSONSerialization.isValidJSONObject(args) else {
            throw SourceError.runtime("Arguments for \(method) cannot be passed to the script.")
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        context.exception = nil
        let result = context.objectForKeyedSubscript("__invoke")?.call(withArguments: [method, json])
        if let exception = context.exception {
            context.exception = nil
            throw SourceError.runtime(Self.describe(exception))
        }
        guard let text = result?.toString() else { throw SourceError.runtime("The script returned nothing.") }
        return Data(text.utf8)
    }

    private static func describe(_ value: JSValue) -> String {
        let message = value.toString() ?? "Script error"
        if let line = value.objectForKeyedSubscript("line"), line.isNumber { return "\(message) (line \(line.toInt32()))" }
        return message
    }

    // MARK: Bridge

    private func installBridge() {
        let arena = self.arena
        let id = manifest.id
        let parse: @convention(block) (String) -> Int = { arena.parse($0) }
        let select: @convention(block) (Int, String) -> [Int] = { arena.select($0, $1) }
        let text: @convention(block) (Int) -> String = { arena.text($0) }
        let html: @convention(block) (Int) -> String = { arena.html($0) }
        let attr: @convention(block) (Int, String) -> String? = { arena.attr($0, $1) }
        let outer: @convention(block) (Int) -> String = { arena.outer($0) }
        let parent: @convention(block) (Int) -> Int = { arena.parent($0) }
        let children: @convention(block) (Int) -> [Int] = { arena.children($0) }
        let log: @convention(block) (String) -> Void = { NSLog("[ext:%@] %@", id, $0) }
        let done: @convention(block) (Int, Bool, String) -> Void = { [weak self] callId, ok, payload in
            if ok { self?.complete(callId, .success(payload)) }
            else if let url = JSChallenge.url(in: payload) { self?.complete(callId, .failure(.challengeRequired(url))) }
            else if payload.contains("terminated") { self?.poison(); self?.complete(callId, .failure(.timeout)) }
            else { self?.complete(callId, .failure(.runtime(payload))) }
        }
        let fetch: @convention(block) (Int, String) -> Void = { [weak self] token, requestJSON in
            guard let self else { return }
            guard let handler = self.fetchHandler else {
                self.settleFetch(token, ok: false, payload: "Network access is not available to this extension."); return
            }
            Task {
                do {
                    let response = try await handler(requestJSON)
                    self.queue.async { self.settleFetch(token, ok: true, payload: response) }
                } catch {
                    let message: String
                    if case SourceError.challengeRequired(let url) = error { message = JSChallenge.message(for: url) }
                    else { message = error.localizedDescription }
                    self.queue.async { self.settleFetch(token, ok: false, payload: message) }
                }
            }
        }
        expose("__h_outer", unsafeBitCast(outer, to: AnyObject.self))
        expose("__h_parent", unsafeBitCast(parent, to: AnyObject.self))
        expose("__h_children", unsafeBitCast(children, to: AnyObject.self))
        expose("__done", unsafeBitCast(done, to: AnyObject.self))
        expose("__fetch", unsafeBitCast(fetch, to: AnyObject.self))
        expose("__h_parse", unsafeBitCast(parse, to: AnyObject.self))
        expose("__h_select", unsafeBitCast(select, to: AnyObject.self))
        expose("__h_text", unsafeBitCast(text, to: AnyObject.self))
        expose("__h_html", unsafeBitCast(html, to: AnyObject.self))
        expose("__h_attr", unsafeBitCast(attr, to: AnyObject.self))
        expose("__log", unsafeBitCast(log, to: AnyObject.self))
    }

    private func expose(_ name: String, _ object: AnyObject) {
        context.setObject(object, forKeyedSubscript: name as NSString)
    }

    /// Captures the native functions in a closure, removes them from the global scope, and exposes
    /// a frozen `host`. The script gets parseHTML and log; nothing else exists.
    static let prelude = #"""
    (function (g) {
      var P = g.__h_parse, S = g.__h_select, T = g.__h_text, H = g.__h_html, A = g.__h_attr, L = g.__log;
      var O = g.__h_outer, PA = g.__h_parent, CH = g.__h_children, F = g.__fetch, D = g.__done;
      delete g.__h_parse; delete g.__h_select; delete g.__h_text; delete g.__h_html; delete g.__h_attr; delete g.__log;
      delete g.__h_outer; delete g.__h_parent; delete g.__h_children; delete g.__fetch; delete g.__done;
      function wrap(id) {
        return Object.freeze({
          text: function () { return T(id); },
          html: function () { return H(id); },
          outerHtml: function () { return O(id); },
          attr: function (name) { var v = A(id, String(name)); return (v === undefined || v === null) ? null : v; },
          select: function (css) { return S(id, String(css)).map(function (n) { return wrap(n); }); },
          first: function (css) { var r = S(id, String(css)); return r.length ? wrap(r[0]) : null; },
          parent: function () { var p = PA(id); return p ? wrap(p) : null; },
          children: function () { return CH(id).map(function (n) { return wrap(n); }); }
        });
      }
      var pending = {}, nextToken = 1;
      function fetchHost(req) {
        return new Promise(function (resolve, reject) {
          var t = nextToken++;
          pending[t] = { resolve: resolve, reject: reject };
          F(t, JSON.stringify(req));
        });
      }
      g.__fetchSettled = function (t, ok, payload) {
        var p = pending[t]; delete pending[t];
        if (!p) return;
        if (ok) { p.resolve(JSON.parse(payload)); } else { p.reject(new Error(payload)); }
      };
      Object.defineProperty(g, "host", { value: Object.freeze({
        log: function (m) { L(String(m)); },
        parseHTML: function (html) { return wrap(P(String(html))); },
        fetch: fetchHost
      }), writable: false, configurable: false });
      g.__invoke = function (name, argsJSON) {
        var args = JSON.parse(argsJSON);
        if (typeof source !== "object" || source === null) { throw new Error("The script does not define a top-level `source` object."); }
        var fn = source[name];
        if (typeof fn !== "function") { throw new Error("source." + name + " is not implemented."); }
        var r = fn.apply(source, args);
        return r === undefined ? "null" : JSON.stringify(r);
      };
      g.__invokeAsync = function (id, name, argsJSON) {
        function fail(e) { D(id, false, String((e && e.message) ? e.message : e)); }
        try {
          var args = JSON.parse(argsJSON);
          if (typeof source !== "object" || source === null) { throw new Error("The script does not define a top-level `source` object."); }
          var fn = source[name];
          if (typeof fn !== "function") { throw new Error("source." + name + " is not implemented."); }
          Promise.resolve(fn.apply(source, args)).then(function (r) {
            D(id, true, r === undefined ? "null" : JSON.stringify(r));
          }, fail);
        } catch (e) { fail(e); }
      };
      g.__has = function (name) { return typeof source === "object" && source !== null && typeof source[name] === "function"; };
    })(this);
    """#
}
