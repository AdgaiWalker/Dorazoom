import CoreGraphics
import Foundation

typealias ShareUploadTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

struct ShareUploadResult: Equatable, Sendable {
    let id: String
    let url: URL
    let imageURL: URL?
    let expiresAt: String?
    let deleteToken: String?
}

enum ShareUploadError: Error, Equatable, Sendable {
    case emptyPayload
    case encodingFailed
    case invalidResponse
    case httpError(statusCode: Int, message: String?)
    case transportFailed(String)
}

private struct ShareAPIResponsePayload: Decodable {
    let ok: Bool?
    let id: String?
    let url: String?
    let imageUrl: String?
    let expiresAt: String?
    let deleteToken: String?
    let error: String?
}

struct ShareLinkUploader: Sendable {
    static let defaultEndpoint = URL(string: "https://s.dorazoom.iwalk.pro/api/shares")!
    static let defaultTimeout: TimeInterval = 20

    let endpoint: URL
    let timeout: TimeInterval
    private let transport: ShareUploadTransport

    init(
        endpoint: URL = ShareLinkUploader.defaultEndpoint,
        timeout: TimeInterval = ShareLinkUploader.defaultTimeout,
        transport: @escaping ShareUploadTransport = ShareLinkUploader.defaultTransport
    ) {
        self.endpoint = endpoint
        self.timeout = timeout
        self.transport = transport
    }

    static let defaultTransport: ShareUploadTransport = { request in
        try await URLSession.shared.data(for: request)
    }

    func upload(
        image: CGImage,
        source: String = "macos",
        title: String? = nil,
        lang: String? = nil
    ) async throws -> ShareUploadResult {
        guard let pngData = MCPHandoffSpool.encodePNG(image) else {
            throw ShareUploadError.encodingFailed
        }
        return try await upload(pngData: pngData, source: source, title: title, lang: lang)
    }

    func upload(
        pngData: Data,
        source: String = "macos",
        title: String? = nil,
        lang: String? = nil
    ) async throws -> ShareUploadResult {
        guard !pngData.isEmpty else {
            throw ShareUploadError.emptyPayload
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.setValue(source, forHTTPHeaderField: "X-DoraZoom-Source")
        if let title, !title.isEmpty {
            request.setValue(String(title.prefix(140)), forHTTPHeaderField: "X-DoraZoom-Title")
        }
        if let lang, !lang.isEmpty {
            request.setValue(lang, forHTTPHeaderField: "X-DoraZoom-Lang")
        }
        request.httpBody = pngData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw ShareUploadError.transportFailed(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ShareUploadError.invalidResponse
        }

        let decoded = try? JSONDecoder().decode(ShareAPIResponsePayload.self, from: data)
        guard (200...299).contains(http.statusCode) else {
            throw ShareUploadError.httpError(statusCode: http.statusCode, message: decoded?.error)
        }

        guard let payload = decoded,
              payload.ok != false,
              let id = payload.id, !id.isEmpty,
              let urlString = payload.url,
              let shareURL = URL(string: urlString),
              let scheme = shareURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw ShareUploadError.invalidResponse
        }

        return ShareUploadResult(
            id: id,
            url: shareURL,
            imageURL: payload.imageUrl.flatMap(URL.init(string:)),
            expiresAt: payload.expiresAt,
            deleteToken: payload.deleteToken
        )
    }
}
