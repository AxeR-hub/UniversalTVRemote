import Foundation
import Network

/// HTTP for discovery and DLNA. These requests carry no credentials and stay on the selected Wi-Fi host.
enum LocalTVHTTP {
    static func url(_ value: String, relativeTo base: URL? = nil, host: String? = nil) -> URL? {
        guard let url = URL(string: value, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let address = url.host, IPv4Address(address) != nil,
              host == nil || address == host,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        return url
    }

    static func data(for request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let host = url.host, SubnetProbe.isLocalIPv4Host(host) else {
            throw DriverError.connectionFailed("Адрес UPnP находится вне локальной сети Wi-Fi")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = request.timeoutInterval
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              http.expectedContentLength <= Int64(maximumBytes) else {
            throw DriverError.badResponse("Ответ UPnP слишком большого размера или имеет неверный формат")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else {
                throw DriverError.badResponse("Ответ UPnP слишком большого размера")
            }
            data.append(byte)
        }
        return (data, http)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
