import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import UnveilCore

private final class MockReplicateURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    static func currentHandler() -> ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = MockReplicateURLProtocol.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func requestBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count > 0 {
            data.append(buffer, count: count)
        } else {
            break
        }
    }
    return data
}

private func makeImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> BitmapImage {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<(width * height) {
        pixels[i * 4] = r
        pixels[i * 4 + 1] = g
        pixels[i * 4 + 2] = b
        pixels[i * 4 + 3] = 255
    }
    return BitmapImage(width: width, height: height, colorSpace: BitmapImage.sRGB, pixels: pixels)
}

private func makeJSONResponse(for url: URL, status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
}

@Suite(.serialized)
struct CloudEngineTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockReplicateURLProtocol.self]
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }

    @Test func testCloudInpaintRequestPollAndDownload() async throws {
        let mask = {
            var mask = AlphaMask(width: 30, height: 20)
            mask.paint(rect: PixelRect(x: 8, y: 6, width: 10, height: 6))
            return mask
        }()
        let image = makeImage(width: 30, height: 20, r: 50, g: 80, b: 110)
        let outputPNG = try ImageWriter.encode(makeImage(width: 16, height: 16, r: 200, g: 100, b: 50), format: .png)

        final class Recorder: @unchecked Sendable {
            var postBodies: [Data] = []
            var postURL: URL?
            var authorizationHeader: String?
            var pollCount = 0
            var downloadCount = 0
        }
        let recorder = Recorder()

        MockReplicateURLProtocol.setHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            let method = request.httpMethod ?? "GET"
            if method == "POST", url.path.hasSuffix("/predictions") {
                recorder.postURL = url
                recorder.authorizationHeader = request.value(forHTTPHeaderField: "Authorization")
                recorder.postBodies.append(requestBody(request) ?? Data())
                let body = """
                {"id":"p1","status":"starting","urls":{"get":"https://api.replicate.com/v1/predictions/p1"}}
                """
                return (makeJSONResponse(for: url, status: 201), Data(body.utf8))
            }
            if method == "GET", url.path == "/v1/predictions/p1" {
                recorder.pollCount += 1
                let body = """
                {"id":"p1","status":"succeeded","output":"https://files.example.invalid/out.png"}
                """
                return (makeJSONResponse(for: url), Data(body.utf8))
            }
            if method == "GET", url.host == "files.example.invalid" {
                recorder.downloadCount += 1
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
                return (response, outputPNG)
            }
            throw URLError(.unsupportedURL)
        }
        defer { MockReplicateURLProtocol.setHandler { _ in throw URLError(.cancelled) } }

        let engine = ReplicateInpaintingEngine(
            config: CloudConfig(modelSlug: "black-forest-labs/flux-fill-pro", token: "test-token"),
            session: makeSession()
        )
        let result = try await engine.inpaint(image: image, mask: mask, progress: nil)

        #expect(result.width == 30)
        #expect(result.height == 20)
        #expect(recorder.postURL?.path == "/v1/models/black-forest-labs/flux-fill-pro/predictions")
        #expect(recorder.authorizationHeader == "Bearer test-token")
        #expect(recorder.postBodies.count == 1)
        #expect(recorder.pollCount == 1)
        #expect(recorder.downloadCount == 1)

        // The request uploads only the crop, as PNG data URIs.
        let body = try #require(recorder.postBodies.first)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let input = try #require(object["input"] as? [String: Any])
        let imageURI = try #require(input["image"] as? String)
        let maskURI = try #require(input["mask"] as? String)
        let prompt = try #require(input["prompt"] as? String)
        #expect(!prompt.isEmpty)
        let imagePrefix = "data:image/png;base64,"
        #expect(imageURI.hasPrefix(imagePrefix))
        #expect(maskURI.hasPrefix(imagePrefix))

        let uploadedImage = try ImageLoader.load(data: Data(base64Encoded: String(imageURI.dropFirst(imagePrefix.count)))!)
        #expect(uploadedImage.width == 30)
        #expect(uploadedImage.height == 20)

        let maskData = Data(base64Encoded: String(maskURI.dropFirst(imagePrefix.count)))!
        let maskSource = try #require(CGImageSourceCreateWithData(maskData as CFData, nil))
        let maskCG = try #require(CGImageSourceCreateImageAtIndex(maskSource, 0, nil))
        let uploadedMask = try #require(AlphaMask(cgImage: maskCG))
        #expect(uploadedMask.selectedPixelCount == mask.selectedPixelCount)
        #expect(uploadedMask.boundingBox() == mask.boundingBox())
    }

    @Test func testCloudAuthErrorIsSurfaced() async throws {
        let image = makeImage(width: 16, height: 16, r: 1, g: 2, b: 3)
        var mask = AlphaMask(width: 16, height: 16)
        mask.paint(rect: PixelRect(x: 4, y: 4, width: 4, height: 4))

        MockReplicateURLProtocol.setHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            return (makeJSONResponse(for: url, status: 401), Data(#"{"detail":"Invalid token"}"#.utf8))
        }
        defer { MockReplicateURLProtocol.setHandler { _ in throw URLError(.cancelled) } }

        let engine = ReplicateInpaintingEngine(
            config: CloudConfig(modelSlug: "owner/name", token: "bad"),
            session: makeSession()
        )
        do {
            _ = try await engine.inpaint(image: image, mask: mask, progress: nil)
            Issue.record("expected cloud failure")
        } catch let error as UnveilError {
            guard case .cloudFailed(let message) = error else {
                Issue.record("unexpected error: \(error)")
                return
            }
            #expect(message.contains("401"))
            #expect(message.contains("Invalid token"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func testUnconfiguredEngineReportsNotConfigured() async throws {
        let image = makeImage(width: 8, height: 8, r: 0, g: 0, b: 0)
        let mask = AlphaMask(width: 8, height: 8)
        let engine = ReplicateInpaintingEngine(config: CloudConfig(modelSlug: "invalid", token: ""), session: makeSession())
        do {
            _ = try await engine.inpaint(image: image, mask: mask, progress: nil)
            Issue.record("expected not configured")
        } catch let error as UnveilError {
            #expect(error == .cloudNotConfigured)
        }
    }
}
