import Foundation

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

public struct URLSessionHTTPClient: HTTPClient {
    public static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    public func get(_ url: URL, etag: String?, lastModified: String?) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return HTTPResponse(
            status: http.statusCode,
            body: data,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }
}
