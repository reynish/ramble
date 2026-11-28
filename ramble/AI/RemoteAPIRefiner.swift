import Foundation

nonisolated public struct RemoteAPIRefiner: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func refine(
        systemPrompt: String,
        userPrompt: String,
        backend: AIBackendConfig
    ) async throws -> String {
        let baseURL = try normalizedBaseURL(for: backend)
        let model = try resolvedModel(for: backend)
        let apiKey = try resolvedAPIKey(for: backend)

        if backend.kind == .cloudAPI && backend.cloudPreset == .anthropic {
            return try await refineWithAnthropic(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey ?? "",
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                backend: backend
            )
        } else {
            return try await refineWithOpenAICompatible(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                backend: backend
            )
        }
    }

    public func testConnection(backend: AIBackendConfig) async -> ConnectionTestResult {
        let startedAt = Date()

        do {
            let baseURL = try normalizedBaseURL(for: backend)
            let apiKey = try resolvedAPIKey(for: backend)

            if backend.kind == .cloudAPI && backend.cloudPreset == .anthropic {
                let model = try resolvedModel(for: backend)
                let endpoint = baseURL.appendingPathComponent("messages")
                let payload = AnthropicMessagesRequest(
                    model: model,
                    max_tokens: 16,
                    temperature: 0.0,
                    system: "Reply only with OK.",
                    messages: [AnthropicMessage(role: "user", content: "OK")]
                )

                let probeTimeout = min(max(5.0, backend.timeoutSeconds), 20.0)
                var request = try makeJSONRequest(
                    url: endpoint,
                    method: "POST",
                    body: payload,
                    timeoutSeconds: probeTimeout
                )
                request.setValue(apiKey ?? "", forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

                let data = try await executeRequest(request, timeoutSeconds: probeTimeout)
                _ = try JSONDecoder().decode(AnthropicMessagesResponse.self, from: data)
                let ms = elapsedMilliseconds(since: startedAt)
                return ConnectionTestResult(
                    succeeded: true,
                    latencyMilliseconds: ms,
                    message: "Connected to Anthropic (\(model)).",
                    discoveredModels: [model]
                )
            } else {
                let endpoint = baseURL.appendingPathComponent("models")
                let probeTimeout = min(max(5.0, backend.timeoutSeconds), 20.0)
                var request = URLRequest(url: endpoint)
                request.httpMethod = "GET"
                request.timeoutInterval = probeTimeout
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                if let apiKey, !apiKey.isEmpty {
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                }
                if backend.kind == .cloudAPI && backend.cloudPreset == .openRouter {
                    request.setValue("Ramble", forHTTPHeaderField: "X-Title")
                }

                let data = try await executeRequest(request, timeoutSeconds: probeTimeout)
                let decoded = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
                let modelIDs = (decoded?.data ?? [])
                    .map(\.id)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

                let ms = elapsedMilliseconds(since: startedAt)
                let message = modelIDs.isEmpty
                    ? "Connected to \(baseURL.host ?? "server")."
                    : "Connected. Discovered \(modelIDs.count) model(s)."

                return ConnectionTestResult(
                    succeeded: true,
                    latencyMilliseconds: ms,
                    message: message,
                    discoveredModels: modelIDs
                )
            }
        } catch {
            let ms = elapsedMilliseconds(since: startedAt)
            return ConnectionTestResult(
                succeeded: false,
                latencyMilliseconds: ms,
                message: error.localizedDescription
            )
        }
    }

    // MARK: - Provider Implementations

    private func refineWithOpenAICompatible(
        baseURL: URL,
        model: String,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String,
        backend: AIBackendConfig
    ) async throws -> String {
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        let payload = OpenAIChatRequest(
            model: model,
            temperature: backend.temperature,
            messages: [
                OpenAIMessage(role: "system", content: systemPrompt),
                OpenAIMessage(role: "user", content: userPrompt)
            ]
        )

        var request = try makeJSONRequest(
            url: endpoint,
            method: "POST",
            body: payload,
            timeoutSeconds: backend.timeoutSeconds
        )
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if backend.kind == .cloudAPI && backend.cloudPreset == .openRouter {
            request.setValue("Ramble", forHTTPHeaderField: "X-Title")
        }

        let data = try await executeRequest(request, timeoutSeconds: backend.timeoutSeconds)
        let decoded: OpenAIChatResponse
        do {
            decoded = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)
        } catch {
            let snippet = String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw RambleError.invalidServerResponse(statusCode: 200, body: "Unexpected response format: \(snippet)")
        }

        let content = decoded.choices.first?.message?.content?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !content.isEmpty else {
            throw RambleError.invalidServerResponse(statusCode: 200, body: "Model returned an empty completion.")
        }
        return content
    }

    private func refineWithAnthropic(
        baseURL: URL,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userPrompt: String,
        backend: AIBackendConfig
    ) async throws -> String {
        let endpoint = baseURL.appendingPathComponent("messages")
        let payload = AnthropicMessagesRequest(
            model: model,
            max_tokens: 8192,
            temperature: backend.temperature,
            system: systemPrompt,
            messages: [
                AnthropicMessage(role: "user", content: userPrompt)
            ]
        )

        var request = try makeJSONRequest(
            url: endpoint,
            method: "POST",
            body: payload,
            timeoutSeconds: backend.timeoutSeconds
        )
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let data = try await executeRequest(request, timeoutSeconds: backend.timeoutSeconds)
        let decoded: AnthropicMessagesResponse
        do {
            decoded = try JSONDecoder().decode(AnthropicMessagesResponse.self, from: data)
        } catch {
            let snippet = String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw RambleError.invalidServerResponse(statusCode: 200, body: "Unexpected Anthropic response: \(snippet)")
        }

        let content = decoded.combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            throw RambleError.invalidServerResponse(statusCode: 200, body: "Anthropic returned an empty message.")
        }
        return content
    }

    // MARK: - URL, Credentials & HTTP Helpers

    public func normalizedBaseURL(for backend: AIBackendConfig) throws -> URL {
        var raw = backend.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty, backend.kind == .cloudAPI {
            raw = backend.cloudPreset.defaultBaseURL
        }
        guard !raw.isEmpty else {
            throw RambleError.networkError("Base URL is empty for \(backend.name).")
        }

        if !raw.lowercased().hasPrefix("http://") && !raw.lowercased().hasPrefix("https://") {
            raw = "http://\(raw)"
        }

        while raw.hasSuffix("/") {
            raw.removeLast()
        }

        for suffix in ["/chat/completions", "/messages", "/models"] {
            if raw.hasSuffix(suffix) {
                raw.removeLast(suffix.count)
                break
            }
        }

        while raw.hasSuffix("/") {
            raw.removeLast()
        }

        guard var url = URL(string: raw), let host = url.host, !host.isEmpty else {
            throw RambleError.networkError("Invalid server URL: '\(backend.baseURL)'.")
        }

        if url.path.isEmpty || url.path == "/" {
            url = url.appendingPathComponent("v1")
        }

        return url
    }

    private func resolvedModel(for backend: AIBackendConfig) throws -> String {
        let trimmed = backend.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if backend.kind == .cloudAPI {
            return backend.cloudPreset.defaultModel
        }
        throw RambleError.networkError("Model name is empty for \(backend.name).")
    }

    private func resolvedAPIKey(for backend: AIBackendConfig) throws -> String? {
        let loaded = KeychainHelper.loadSecret(account: backend.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmpty = (loaded?.isEmpty == false) ? loaded : nil

        if backend.kind == .cloudAPI && nonEmpty == nil {
            throw RambleError.missingAPIKey(backendName: backend.name)
        }
        return nonEmpty
    }

    private func makeJSONRequest<Body: Encodable>(
        url: URL,
        method: String,
        body: Body,
        timeoutSeconds: Double
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = max(1.0, timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func executeRequest(_ request: URLRequest, timeoutSeconds: Double) async throws -> Data {
        let data: Data
        let response: URLResponse

        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw RambleError.timeout(seconds: timeoutSeconds)
            default:
                throw RambleError.networkError(urlError.localizedDescription)
            }
        } catch {
            throw RambleError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RambleError.networkError("Invalid non-HTTP response.")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorMessage = extractErrorMessage(from: data)
            throw RambleError.invalidServerResponse(statusCode: httpResponse.statusCode, body: errorMessage)
        }

        return data
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let apiError = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) {
            if let message = apiError.error?.message, !message.isEmpty {
                return message
            }
            if let message = apiError.message, !message.isEmpty {
                return message
            }
        }

        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty {
            return "Empty error body"
        }
        return raw.count > 500 ? String(raw.prefix(500)) + "…" : raw
    }

    private func elapsedMilliseconds(since start: Date) -> Int {
        max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
    }
}

// MARK: - Wire DTOs

nonisolated private struct OpenAIChatRequest: Encodable, Sendable {
    let model: String
    let temperature: Double
    let messages: [OpenAIMessage]
}

nonisolated private struct OpenAIMessage: Encodable, Sendable {
    let role: String
    let content: String
}

nonisolated private struct OpenAIChatResponse: Decodable, Sendable {
    struct Choice: Decodable, Sendable {
        struct Message: Decodable, Sendable {
            let content: String?
        }

        let message: Message?
    }

    let choices: [Choice]
}

nonisolated private struct OpenAIModelsResponse: Decodable, Sendable {
    struct ModelEntry: Decodable, Sendable {
        let id: String
    }

    let data: [ModelEntry]
}

nonisolated private struct AnthropicMessagesRequest: Encodable, Sendable {
    let model: String
    let max_tokens: Int
    let temperature: Double
    let system: String
    let messages: [AnthropicMessage]
}

nonisolated private struct AnthropicMessage: Encodable, Sendable {
    let role: String
    let content: String
}

nonisolated private struct AnthropicMessagesResponse: Decodable, Sendable {
    struct ContentBlock: Decodable, Sendable {
        let type: String
        let text: String?
    }

    let content: [ContentBlock]

    var combinedText: String {
        content
            .filter { $0.type == "text" }
            .compactMap(\.text)
            .joined()
    }
}

nonisolated private struct APIErrorEnvelope: Decodable, Sendable {
    struct ErrorDetail: Decodable, Sendable {
        let message: String?
    }

    let error: ErrorDetail?
    let message: String?
}
