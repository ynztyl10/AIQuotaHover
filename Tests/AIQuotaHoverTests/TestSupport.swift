import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

final class HTTPFixture: @unchecked Sendable {
    struct Reply {
        var status = 200
        var data = Data("{}".utf8)
        var headers: [String: String] = [:]
        var url: URL? = nil
        var nonHTTP = false
        var error: Error? = nil
        var deliveryGate: DispatchSemaphore? = nil
        static func json(_ value: Any, status: Int = 200) -> Reply {
            Reply(status: status, data: try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed))
        }
    }
    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []
    init(_ replies: [Reply]) { self.replies = replies }
    func next(_ request: URLRequest) -> Reply {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        guard !replies.isEmpty else { return Reply(error: URLError(.resourceUnavailable)) }
        return replies.removeFirst()
    }
}

final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var fixtures: [String: HTTPFixture] = [:]
    static func install(_ fixture: HTTPFixture, id: String) {
        lock.lock(); defer { lock.unlock() }; fixtures[id] = fixture
    }
    static func remove(_ id: String) { lock.lock(); defer { lock.unlock() }; fixtures[id] = nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let fixture = Self.fixtures[request.value(forHTTPHeaderField: "X-Fixture-ID") ?? ""]
        Self.lock.unlock()
        guard let fixture else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = fixture.next(request)
        if let gate = reply.deliveryGate { _ = gate.wait(timeout: .now() + 5) }
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: error); return }
        let url = reply.url ?? request.url!
        let response: URLResponse = reply.nonHTTP
            ? URLResponse(url: url, mimeType: "application/json", expectedContentLength: reply.data.count, textEncodingName: "utf-8")
            : HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class TestSandbox {
    let home: URL
    let suite = "AIQuotaHover.tests." + UUID().uuidString
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }
    func write(_ path: String, _ data: Data) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
    func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
    func json(_ path: String, _ value: Any) throws { try write(path, JSONSerialization.data(withJSONObject: value)) }
    func run<T>(_ replies: [HTTPFixture.Reply] = [], body: (HTTPFixture) async throws -> T) async rethrows -> T {
        let id = UUID().uuidString, fixture = HTTPFixture(replies)
        FixtureURLProtocol.install(fixture, id: id)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FixtureURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-Fixture-ID": id]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel(); FixtureURLProtocol.remove(id) }
        return try await QuotaEnvironment.$home.withValue(home) {
            try await QuotaEnvironment.$environment.withValue([:]) {
                try await QuotaEnvironment.$defaultsSuite.withValue(suite) {
                    try await QuotaEnvironment.$executableDirectories.withValue([]) {
                        try await QuotaEnvironment.$session.withValue(session) {
                            try await QuotaEnvironment.$storageReader.withValue(SafeStorageReader(readPassword: { _, _ in .missing })) {
                                try await body(fixture)
                            }
                        }
                    }
                }
            }
        }
    }
}

func requireQuota(_ result: FetchOutcome, sourceLocation: SourceLocation = #_sourceLocation) throws -> QuotaItem {
    guard case .success(let item) = result else {
        Issue.record("Expected quota, got \(result)", sourceLocation: sourceLocation)
        throw URLError(.cannotParseResponse)
    }
    return item
}

func outcomeKind(_ result: FetchOutcome) -> String {
    switch result {
    case .success: return "success"
    case .needsKeychainAuth: return "authorization"
    case .unconfigured: return "unconfigured"
    case .authExpired: return "expired"
    case .transientFailure: return "failure"
    }
}
