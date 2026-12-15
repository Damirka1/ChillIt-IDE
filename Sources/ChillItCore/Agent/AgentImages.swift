import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The OpenAI Images API on the chat model's server: `POST /images/generations` (JSON) and `POST /images/edits`
/// (multipart with the reference image). Asks for `b64_json` and never follows a returned URL, so the request stays on
/// the configured endpoint. A busy server or a server error before an image arrives is retried a bounded number of
/// times; a timeout is not, because the server may still be rendering. Ported from Chiller's OpenAiImageService.
public struct AgentImageService: Sendable {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    public let supportsEditing: Bool

    static let timeout: TimeInterval = 180
    static let maxAttempts = 3
    static let maxResponseBytes = 64 * 1_048_576
    static let maxReferenceBytes = 20 * 1_048_576
    static let maxImagesPerRun = 4
    static let defaultSize = "1024x1024"

    public init(baseURL: String, apiKey: String, model: String, supportsEditing: Bool) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.supportsEditing = supportsEditing
    }

    /// The server's image model from its catalog, or nil when it has none.
    public static func discover(profile: AIModelProfile, env: [String: String], client: AIClient = .shared) async -> AgentImageService? {
        guard let models = try? await client.fetchModels(profile: profile, env: env).models,
              let image = models.first(where: { $0.capabilities.contains("image_generation") }) else { return nil }
        return AgentImageService(baseURL: profile.resolvedBaseURL(env: env), apiKey: profile.resolvedAPIKey(env: env), model: image.id,
                                 supportsEditing: image.capabilities.contains("image_editing"))
    }

    public struct Image: Sendable {
        public let bytes: Data
        public let mimeType: String
    }

    public func generate(prompt: String, size: String, reference: Image?) async throws -> Image {
        if reference != nil && !supportsEditing {
            throw AgentToolError("UNSUPPORTED", "The image model cannot edit images", recovery: "Generate a new image from a text prompt instead")
        }
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await request(prompt: prompt, size: size, reference: reference)
            } catch let retry as Retry {
                if attempt >= Self.maxAttempts { throw retry.error }
                try await Task.sleep(for: .milliseconds(retry.delayMs))
            }
        }
    }

    private struct Retry: Error {
        let error: AgentToolError
        let delayMs: Int
    }

    private func request(prompt: String, size: String, reference: Image?) async throws -> Image {
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + (reference == nil ? "/images/generations" : "/images/edits")) else {
            throw AgentToolError("UNSUPPORTED", "The image endpoint URL is not valid")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.timeout
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let reference {
            let boundary = "chillit-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func field(_ name: String, _ value: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            field("model", model)
            field("prompt", prompt)
            field("size", size)
            field("n", "1")
            field("response_format", "b64_json")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"reference.\(Self.fileExtension(reference.mimeType))\"\r\nContent-Type: \(reference.mimeType)\r\n\r\n".utf8))
            body.append(reference.bytes)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            request.httpBody = body
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: JSONValue = ["model": .string(model), "prompt": .string(prompt), "size": .string(size), "n": 1, "response_format": "b64_json"]
            request.httpBody = body.encoded()
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await AIClient.shared.performData(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw AgentToolError("PROVIDER_TIMEOUT", "The image model did not answer within \(Int(Self.timeout)) s", recovery: "Try a simpler prompt or a smaller size")
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw Retry(error: AgentToolError("PROVIDER_TRANSPORT_ERROR", "Image provider connection failed"), delayMs: 2_000)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200...299).contains(status) {
            guard data.count <= Self.maxResponseBytes else { throw AgentToolError("RESPONSE_TOO_LARGE", "Image response exceeded 64 MiB") }
            return try Self.decode(data)
        }
        let detail = (try? JSONDecoder().decode(JSONValue.self, from: data.prefix(16_384)))
            .flatMap { $0["error"]?["message"]?.stringValue ?? $0["detail"]?.stringValue ?? $0["error"]?.stringValue }
            .map { ": " + $0.prefix(300) } ?? ""
        switch status {
        case 401, 403: throw AgentToolError("AUTHENTICATION_FAILED", "Image provider rejected credentials (HTTP \(status))")
        case 429: throw Retry(error: AgentToolError("RATE_LIMITED", "Image provider rate limit reached"), delayMs: 2_000)
        case 500...599: throw Retry(error: AgentToolError("PROVIDER_HTTP_ERROR", "Image provider failed (HTTP \(status))\(detail)"), delayMs: 2_000)
        case 400...499: throw AgentToolError("IMAGE_REQUEST_REJECTED", "Image provider rejected the request (HTTP \(status))\(detail)",
                                             recovery: "Adjust the prompt, size or reference image")
        default: throw AgentToolError("PROVIDER_HTTP_ERROR", "Image provider request failed (HTTP \(status))")
        }
    }

    static func decode(_ body: Data) throws -> Image {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            throw AgentToolError("MALFORMED_RESPONSE", "Image provider returned malformed JSON")
        }
        guard let first = root["data"]?.arrayValue?.first else { throw AgentToolError("MALFORMED_RESPONSE", "Image provider returned no image") }
        guard let b64 = first["b64_json"]?.stringValue else {
            if first["url"] != nil {
                throw AgentToolError("UNSUPPORTED_RESPONSE", "Image provider returned a URL instead of image data; only b64_json is accepted")
            }
            throw AgentToolError("MALFORMED_RESPONSE", "Image provider returned no image data")
        }
        guard let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
            throw AgentToolError("MALFORMED_RESPONSE", "Image data is not valid base64")
        }
        guard let mime = mimeType(bytes) else { throw AgentToolError("MALFORMED_RESPONSE", "Image data is not PNG, JPEG or WebP") }
        return Image(bytes: bytes, mimeType: mime)
    }

    static let extensions: [String: String] = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp"]

    static func fileExtension(_ mime: String) -> String {
        switch mime { case "image/jpeg": return "jpg"; case "image/webp": return "webp"; default: return "png" }
    }

    static func mimeType(_ bytes: Data) -> String? {
        let b = [UInt8](bytes.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return nil
    }

    /// Width and height from a PNG header.
    static func pngSize(_ bytes: Data) -> (Int, Int)? {
        let b = [UInt8](bytes.prefix(24))
        guard b.count == 24, b.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        func int(_ at: Int) -> Int { b[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        return (int(16), int(20))
    }
}
