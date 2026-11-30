import Foundation
import Synchronization

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data
    public var etag: String?
    public var lastModified: String?

    public init(status: Int, body: Data = Data(), etag: String? = nil, lastModified: String? = nil) {
        self.status = status
        self.body = body
        self.etag = etag
        self.lastModified = lastModified
    }

    /// True for `304 Not Modified`: nothing to parse.
    public var notModified: Bool { status == 304 }
}

public protocol HTTPClient: Sendable {
    /// GET `url`. When `etag` / `lastModified` are given they are sent as
    /// `If-None-Match` / `If-Modified-Since`. Any HTTP status, including 304,
    /// is a normal result; only transport failures throw.
    func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse
}

extension HTTPClient {
    /// Unconditional GET.
    public func get(_ url: URL) async throws -> HTTPResponse {
        try await get(url, etag: nil, lastModified: nil)
    }
}

/// Why a response was not accepted: a redirect off the site, or a body too large to read.
public struct HTTPClientError: Error, CustomStringConvertible {
    public let description: String
}

public struct URLSessionHTTPClient: HTTPClient {
    public static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
    /// The largest body read. The biggest source answer was 0.9 MB (Latent Space's feed,
    /// 2026-11-30); a body past this is refused before it is parsed.
    public static let bodyLimit = 10_000_000

    private let session: URLSession
    private let bodyLimit: Int

    public init() {
        self.init(configuration: .ephemeral, bodyLimit: Self.bodyLimit)
    }

    init(configuration config: URLSessionConfiguration, bodyLimit: Int) {
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
        self.bodyLimit = bodyLimit
    }

    public func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let guardian = Redirects()
        let (bytes, response) = try await session.bytes(for: request, delegate: guardian)
        if let refused = guardian.refused.withLock({ $0 }) {
            throw HTTPClientError(description: "it redirected to \(refused), outside its own site")
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let tooLarge = HTTPClientError(description: "the answer is larger than \(bodyLimit / 1_000_000) MB")
        if http.expectedContentLength > bodyLimit { throw tooLarge }
        var body = Data()
        for try await byte in bytes {
            guard body.count < bodyLimit else { throw tooLarge }
            body.append(byte)
        }
        return HTTPResponse(
            status: http.statusCode,
            body: body,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    /// Whether two hosts are one site: the same last two labels (`www.latent.space` and
    /// `latent.space`). Every redirect the sources made on 2026-11-30 stayed on its site
    /// (blog.google, mistral.ai, www.latent.space to latent.space), so there is no allow-list.
    /// ponytail: two labels, not the public suffix list; a source under a suffix such as
    /// co.uk would count every co.uk host as its site.
    static func sameSite(_ a: String, _ b: String) -> Bool {
        let site = { (host: String) in host.lowercased().split(separator: ".").suffix(2).joined(separator: ".") }
        return site(a) == site(b)
    }

    /// Follows a redirect only to https on the same site as the request, so a source cannot
    /// send the app to another host.
    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        let refused = Mutex<String?>(nil)

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            let from = task.originalRequest?.url?.host() ?? ""
            guard let to = request.url, to.scheme == "https", let host = to.host(),
                  URLSessionHTTPClient.sameSite(from, host) else {
                refused.withLock { $0 = request.url.map { "\($0.scheme ?? "")://\($0.host() ?? "")" } ?? "nowhere" }
                return nil
            }
            return request
        }
    }
}
