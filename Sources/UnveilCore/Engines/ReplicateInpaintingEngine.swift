import Foundation
import CoreGraphics

public struct CloudConfig: Sendable {
    /// Replicate model slug in the form "owner/name" (official models).
    public var modelSlug: String
    /// User-supplied Replicate API token. Never stored in UserDefaults by this library.
    public var token: String

    public init(modelSlug: String, token: String) {
        self.modelSlug = modelSlug
        self.token = token
    }
}

/// Optional cloud inpainting through Replicate's HTTP API.
/// Only the crop passed in by RepairPipeline (mask + context, not the full image) is uploaded.
public final class ReplicateInpaintingEngine: InpaintingEngine, @unchecked Sendable {
    public let id = "cloud-replicate"
    public let displayName = "云端修复（Flux Fill）"
    public let requiresNetwork = true

    private let config: CloudConfig
    private let session: URLSession
    private let prompt = "Remove the masked watermark or object and reconstruct the background naturally. Keep the rest of the image unchanged."

    public init(config: CloudConfig, session: URLSession? = nil) {
        self.config = config
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: configuration)
        }
    }

    public func isAvailable() async -> Bool {
        let parts = config.modelSlug.split(separator: "/")
        return parts.count == 2 && !config.token.isEmpty
    }

    public func inpaint(
        image: BitmapImage,
        mask: AlphaMask,
        progress: (@Sendable (Double?) -> Void)?
    ) async throws -> BitmapImage {
        guard mask.width == image.width, mask.height == image.height else {
            throw UnveilError.maskSizeMismatch
        }
        try Task.checkCancellation()
        guard case let parts = config.modelSlug.split(separator: "/"), parts.count == 2, !config.token.isEmpty else {
            throw UnveilError.cloudNotConfigured
        }
        let owner = String(parts[0])
        let name = String(parts[1])
        guard let createURL = URL(string: "https://api.replicate.com/v1/models/\(owner)/\(name)/predictions") else {
            throw UnveilError.cloudNotConfigured
        }

        progress?(0.05)
        let opaque = image.opaqueUnpremultiplied()
        let imagePNG = try ImageWriter.encode(opaque, format: .png)
        let maskPNG = try ImageWriter.encodeMaskPNG(mask)
        var input: [String: Any] = [
            "image": "data:image/png;base64," + imagePNG.base64EncodedString(),
            "mask": "data:image/png;base64," + maskPNG.base64EncodedString(),
            "prompt": prompt,
        ]
        // FLUX Fill models accept output_format; PNG is the most portable for ImageIO.
        if config.modelSlug.lowercased().contains("flux") {
            input["output_format"] = "png"
        }

        var request = URLRequest(url: createURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["input": input])

        var prediction = try await send(request, expecting: ReplicatePrediction.self, progress: progress)
        progress?(0.2)

        let pollURL = prediction.urls?.get.flatMap(URL.init(string:))
            ?? prediction.id.flatMap { URL(string: "https://api.replicate.com/v1/predictions/\($0)") }

        var attempts = 0
        while prediction.status == "starting" || prediction.status == "processing" {
            try Task.checkCancellation()
            guard let pollURL else {
                throw UnveilError.cloudFailed("服务返回了未知的预测状态")
            }
            attempts += 1
            if attempts > 150 {
                throw UnveilError.cloudFailed("等待云端处理超时，请稍后在 Replicate 控制台查看")
            }
            try await Task.sleep(nanoseconds: attempts < 10 ? 1_000_000_000 : 2_000_000_000)
            var pollRequest = URLRequest(url: pollURL)
            pollRequest.httpMethod = "GET"
            pollRequest.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
            pollRequest.setValue("application/json", forHTTPHeaderField: "Accept")
            prediction = try await send(pollRequest, expecting: ReplicatePrediction.self, progress: nil)
            progress?(0.3 + min(0.4, Double(attempts) * 0.02))
        }

        guard prediction.status == "succeeded" else {
            if prediction.status == "canceled" {
                throw UnveilError.cancelled
            }
            let detail = prediction.error ?? "云端预测失败（\(prediction.status)）"
            throw UnveilError.cloudFailed(detail)
        }
        guard let outputURL = prediction.output?.firstURL else {
            throw UnveilError.cloudFailed("云端没有返回图片")
        }

        try Task.checkCancellation()
        var downloadRequest = URLRequest(url: outputURL)
        downloadRequest.httpMethod = "GET"
        let (downloadData, downloadResponse) = try await session.data(for: downloadRequest)
        guard let http = downloadResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UnveilError.cloudFailed("下载云端结果失败")
        }
        let outputImage = try ImageLoader.load(data: downloadData)
        let resized = try EngineImageOps.resize(outputImage, width: image.width, height: image.height)
        progress?(1.0)
        return resized
    }

    private func send<T: Decodable>(
        _ request: URLRequest,
        expecting type: T.Type,
        progress: (@Sendable (Double?) -> Void)?
    ) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw UnveilError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw UnveilError.cancelled
        } catch {
            throw UnveilError.cloudFailed("网络请求失败：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw UnveilError.cloudFailed("云端返回了无效响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = ReplicateInpaintingEngine.errorDetail(from: data)
            if http.statusCode == 401 || http.statusCode == 403 {
                throw UnveilError.cloudFailed("API Token 无效或无权限（HTTP \(http.statusCode)）\(detail)")
            }
            if http.statusCode == 429 {
                throw UnveilError.cloudFailed("请求过于频繁或额度不足（HTTP 429）\(detail)")
            }
            throw UnveilError.cloudFailed("HTTP \(http.statusCode)\(detail)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw UnveilError.cloudFailed("无法解析云端响应：\(error.localizedDescription)")
        }
    }

    static func errorDetail(from data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ""
        }
        let keys = ["detail", "error", "title", "message"]
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty {
                return "：\(value)"
            }
        }
        return ""
    }
}

struct ReplicatePrediction: Decodable {
    struct URLs: Decodable {
        let get: String?
        let cancel: String?
    }
    let id: String?
    let status: String
    let output: ReplicateOutput?
    let error: String?
    let urls: URLs?
}

/// Replicate image outputs can be a URL string, a list of URL strings, or null.
enum ReplicateOutput: Decodable {
    case url(String)
    case urls([String])
    case none

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .none
            return
        }
        if let string = try? container.decode(String.self) {
            self = .url(string)
            return
        }
        if let array = try? container.decode([String].self) {
            self = .urls(array)
            return
        }
        self = .none
    }

    var firstURL: URL? {
        switch self {
        case .url(let string):
            return URL(string: string)
        case .urls(let array):
            return array.first.flatMap(URL.init(string:))
        case .none:
            return nil
        }
    }
}
