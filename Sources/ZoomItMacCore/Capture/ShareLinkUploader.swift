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

    private enum CodingKeys: String, CodingKey {
        case ok, id, url, imageUrl, expiresAt, deleteToken, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        deleteToken = try container.decodeIfPresent(String.self, forKey: .deleteToken)
        error = try container.decodeIfPresent(String.self, forKey: .error)

        if let str = try? container.decodeIfPresent(String.self, forKey: .expiresAt) {
            expiresAt = str
        } else if let ms = try? container.decodeIfPresent(Int64.self, forKey: .expiresAt) {
            expiresAt = Self.formatEpochMilliseconds(Double(ms))
        } else if let ms = try? container.decodeIfPresent(Double.self, forKey: .expiresAt) {
            expiresAt = Self.formatEpochMilliseconds(ms)
        } else {
            expiresAt = nil
        }
    }

    private static func formatEpochMilliseconds(_ ms: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: ms / 1000.0))
    }
}

struct ShareLinkUploader: Sendable {
    static let defaultEndpoint = URL(string: "https://s.dorazoom.goodloop.si/api/shares")!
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
