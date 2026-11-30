import Foundation
import Synchronization
import Testing

@testable import AiNewsCore

/// Answers requests from a table instead of the network: a body, or a redirect.
private final class Stub: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable { case body(String), redirect(String) }
    static let answers = Mutex<[String: Answer]>([:])
    static let asked = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        Self.asked.withLock { $0.append(url.absoluteString) }
        switch Self.answers.withLock({ $0[url.absoluteString] }) {
        case .redirect(let location)?:
            let response = HTTPURLResponse(url: url, statusCode: 301, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": location])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: response)
        case .body(let body)?:
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        }
    }
}

private func client(limit: Int = URLSessionHTTPClient.bodyLimit) -> URLSessionHTTPClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    return URLSessionHTTPClient(configuration: configuration, bodyLimit: limit)
}

@Test func aRedirectWithinTheSiteIsFollowed() async throws {
    Stub.answers.withLock {
        $0["https://www.latent.test/feed"] = .redirect("https://latent.test/feed")
        $0["https://latent.test/feed"] = .body("<rss/>")
    }
    let response = try await client().get(URL(string: "https://www.latent.test/feed")!)
    #expect(response.status == 200)
    #expect(String(decoding: response.body, as: UTF8.self) == "<rss/>")
}

@Test func aRedirectToAnotherSiteIsRefused() async throws {
    Stub.answers.withLock {
        $0["https://feeds.one.test/rss"] = .redirect("https://elsewhere.test/rss")
        $0["https://elsewhere.test/rss"] = .body("<rss/>")
    }
    await #expect(throws: (any Error).self) { try await client().get(URL(string: "https://feeds.one.test/rss")!) }
    #expect(!Stub.asked.withLock { $0 }.contains("https://elsewhere.test/rss"))
}

@Test func aRedirectToPlainHTTPIsRefused() async throws {
    Stub.answers.withLock {
        $0["https://two.test/rss"] = .redirect("http://two.test/rss")
        $0["http://two.test/rss"] = .body("<rss/>")
    }
    await #expect(throws: (any Error).self) { try await client().get(URL(string: "https://two.test/rss")!) }
    #expect(!Stub.asked.withLock { $0 }.contains("http://two.test/rss"))
}

@Test func aBodyOverTheLimitIsRefused() async throws {
    Stub.answers.withLock { $0["https://big.test/feed"] = .body(String(repeating: "x", count: 5000)) }
    await #expect(throws: (any Error).self) { try await client(limit: 1000).get(URL(string: "https://big.test/feed")!) }
    #expect(try await client(limit: 5000).get(URL(string: "https://big.test/feed")!).body.count == 5000)
}

@Test func sameSiteComparesTheLastTwoLabels() {
    #expect(URLSessionHTTPClient.sameSite("www.latent.space", "latent.space"))
    #expect(URLSessionHTTPClient.sameSite("blog.google", "blog.google"))
    #expect(!URLSessionHTTPClient.sameSite("deepmind.google", "blog.google"))
    #expect(!URLSessionHTTPClient.sameSite("openai.com", "openai.com.evil.test"))
}
