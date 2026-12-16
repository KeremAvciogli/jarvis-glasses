import Foundation

enum CustomAIError: LocalizedError {
    case missingConfiguration
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            return "Özel AI için Base URL ve API Anahtarı Ayarlar sekmesinden girilmelidir."
        case .invalidURL:
            return "Özel AI endpoint URL'si geçersiz."
        case .httpError(let code, let message):
            return "Özel AI HTTP \(code) hatası: \(message)"
        case .emptyResponse:
            return "Özel AI modelinden boş yanıt döndü."
        }
    }
}

struct CustomAIClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func sendChatCompletion(
        prompt: String,
        jpegData: Data? = nil,
        baseURL: String,
        model: String,
        apiKey: String
    ) async throws -> String {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedURL.isEmpty, !trimmedKey.isEmpty else {
            throw CustomAIError.missingConfiguration
        }

        guard let endpoint = resolveCompletionsURL(from: trimmedURL) else {
            throw CustomAIError.invalidURL
        }

        let systemPrompt = "Sen KeremMeta akıllı gözlük asistanı Jarvis'sin. Yanıtlarını Türkçe, net, doğal ve kulaklıktan sesli okunmaya uygun kısalıkta ver."

        let userContent: Any
        if let jpegData = jpegData {
            let base64 = jpegData.base64EncodedString()
            userContent = [
                [
                    "type": "text",
                    "text": prompt
                ],
                [
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/jpeg;base64,\(base64)"
                    ]
                ]
            ]
        } else {
            userContent = prompt
        }

        let requestBody: [String: Any] = [
            "model": trimmedModel.isEmpty ? "gpt-4o-mini" : trimmedModel,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ],
            "max_tokens": 450,
            "temperature": 0.4
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw CustomAIError.emptyResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "Bilinmeyen hata"
            throw CustomAIError.httpError(statusCode: httpResponse.statusCode, message: String(bodyText.prefix(240)))
        }

        let decoded = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !content.isEmpty else {
            throw CustomAIError.emptyResponse
        }

        return content
    }

    private func resolveCompletionsURL(from base: String) -> URL? {
        let normalized = base.hasSuffix("/") ? String(base.dropLast()) : base
        if normalized.hasSuffix("/chat/completions") {
            return URL(string: normalized)
        } else if normalized.hasSuffix("/v1") {
            return URL(string: "\(normalized)/chat/completions")
        } else {
            return URL(string: "\(normalized)/v1/chat/completions")
        }
    }
}

private struct OpenAIChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
    }
    let choices: [Choice]
}
