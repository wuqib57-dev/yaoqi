import Foundation
import VaultCore

enum LocalAPITransport {
    static func send(_ request: URLRequest) async throws -> Data {
        if let url = request.url, url.host?.hasSuffix(".example.test") == true {
            if url.path == "/token" && request.httpMethod == "POST" {
                return try JSONSerialization.data(withJSONObject: ["access_token": "demo-exchange-token"])
            }
            if url.path == "/status" && request.httpMethod == "GET" {
                return try JSONSerialization.data(withJSONObject: ["status": "示例服务运行正常"])
            }
            throw VaultError.invalidResponse
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.url == request.url, response.expectedContentLength <= 65_536
        else { throw VaultError.invalidResponse }

        var data = Data()
        for try await byte in bytes {
            guard data.count < 65_536 else { throw VaultError.invalidResponse }
            data.append(byte)
        }
        return data
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
