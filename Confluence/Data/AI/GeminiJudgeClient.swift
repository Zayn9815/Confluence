import Foundation
import SignalEngine

/// Optional Gemini second-opinion & breaking-news catalyst judge (`AIJudgeClient`).
/// - Sends API key ONLY via `x-goog-api-key` header (never query strings or logs).
/// - Uses `thinkingLevel: "LOW"` and `maxOutputTokens: 2048` (with 1 relaxed retry on HTTP 400 for non-thinking models).
/// - Enforces strict JSON schema and shared user-configured daily call limit across all AI providers.
/// - Never overrides deterministic code risk/confluence gates.
public enum GeminiModelOption: String, Codable, Sendable, CaseIterable, Identifiable {
    case hydrogen = "gemini-4-hydrogen"
    case neon = "gemini-4-neon"
    case carbon = "gemini-4-carbon"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hydrogen: return "Gemini 4 Hydrogen (Fast · Default)"
        case .neon: return "Gemini 4 Neon (Balanced)"
        case .carbon: return "Gemini 4 Carbon (Deep)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .hydrogen: return "Gemini 4 Hydrogen"
        case .neon: return "Gemini 4 Neon"
        case .carbon: return "Gemini 4 Carbon"
        }
    }
}

public actor GeminiJudgeClient: AIJudgeClient {
    public nonisolated let provider: AIProviderOption = .gemini
    public static let modelID = "gemini-4-hydrogen"

    private let http: any HTTPTransport
    private let suiteName: String?

    public init(http: any HTTPTransport, suiteName: String? = nil) {
        self.http = http
        self.suiteName = suiteName
    }

    public func dailyUsageCount() -> Int {
        AIDailyUsageTracker.currentCount(suiteName: suiteName)
    }

    /// Verified `aistudio.google.com/api-reference/models/list-models`:
    /// `GET https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000` with `x-goog-api-key` header,
    /// filtering `supportedGenerationMethods.contains("generateContent")`, stripping `"models/"` prefix,
    /// and following `nextPageToken`.
    public func listModels(apiKey: String) async throws -> [AIModelInfo] {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw NetworkAdapterError.missingAPIKey("Gemini")
        }

        struct ModelsResponse: Decodable {
            struct ModelItem: Decodable {
                let name: String
                let displayName: String?
                let supportedGenerationMethods: [String]?
            }
            let models: [ModelItem]?
            let nextPageToken: String?
        }

        var collected: [AIModelInfo] = []
        var pageToken: String? = nil
        var pagesFetched = 0

        repeat {
            var comps = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            var items = [URLQueryItem(name: "pageSize", value: "1000")]
            if let token = pageToken, !token.isEmpty {
                items.append(URLQueryItem(name: "pageToken", value: token))
            }
            comps.queryItems = items
            guard let url = comps.url else {
                throw NetworkAdapterError.invalidURL("Gemini models.list")
            }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")

            let res = try await sendHandling429(req)
            let decoded = try JSONDecoder().decode(ModelsResponse.self, from: res.data)

            for item in decoded.models ?? [] {
                let methods = item.supportedGenerationMethods ?? []
                guard methods.contains("generateContent") else { continue }
                let cleanID = item.name.hasPrefix("models/")
                    ? String(item.name.dropFirst("models/".count))
                    : item.name
                guard !cleanID.isEmpty else { continue }
                let label = (item.displayName?.isEmpty == false) ? item.displayName! : cleanID
                collected.append(AIModelInfo(
                    id: cleanID,
                    displayName: label,
                    provider: .gemini,
                    isFree: false
                ))
            }

            pageToken = decoded.nextPageToken
            pagesFetched += 1
        } while (pageToken?.isEmpty == false) && pagesFetched < 5

        return collected
    }

    private static func sanitizedModelID(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("models/") {
            trimmed = String(trimmed.dropFirst("models/".count))
        }
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(".."),
              !trimmed.contains("?"),
              !trimmed.contains("#")
        else {
            throw NetworkAdapterError.invalidURL(raw)
        }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed), !encoded.isEmpty else {
            throw NetworkAdapterError.invalidURL(raw)
        }
        return encoded
    }

    public func judgeSignal(
        _ signal: TradeSignal,
        apiKey: String,
        dailyLimit: Int,
        modelID: String = GeminiJudgeClient.modelID
    ) async throws -> ReflexJudgment {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw NetworkAdapterError.missingAPIKey("Gemini")
        }
        guard let reservedKey = AIDailyUsageTracker.tryReserveSlotKey(dailyLimit: dailyLimit, suiteName: suiteName) else {
            let used = AIDailyUsageTracker.currentCount(suiteName: suiteName)
            throw NetworkAdapterError.dailyLimitReached("AI (\(used)/\(dailyLimit))")
        }

        let systemPrompt = AIJudgePromptBuilder.signalSystemInstruction
        let userPrompt = AIJudgePromptBuilder.signalUserPrompt(for: signal)

        let schema: [String: Any] = [
            "type": "object",
            "required": ["regime", "direction", "setup_quality", "confidence", "risk_state", "agree", "catalyst_bias", "invalidation_check"],
            "properties": [
                "regime": ["type": "string", "enum": ["trending", "mean_reverting", "high_vol", "crisis"]],
                "direction": ["type": "string", "enum": ["long", "short", "neutral"]],
                "setup_quality": ["type": "integer", "minimum": 0, "maximum": 3],
                "confidence": ["type": "number", "minimum": 0.0, "maximum": 1.0],
                "risk_state": ["type": "string", "enum": ["safe", "near_limit", "reduce"]],
                "agree": ["type": "boolean"],
                "catalyst_bias": ["type": "string", "enum": ["bullish", "bearish", "neutral", "none"]],
                "invalidation_check": ["type": "string", "minLength": 1, "maxLength": 220]
            ]
        ]

        func makeRequest(includeThinking: Bool, includeSchema: Bool) throws -> URLRequest {
            var genConfig: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 2048
            ]
            if includeSchema {
                genConfig["responseMimeType"] = "application/json"
                genConfig["responseJsonSchema"] = schema
            }
            if includeThinking {
                genConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
            }
            let body: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": systemPrompt]]
                ],
                "contents": [
                    ["role": "user", "parts": [["text": userPrompt]]]
                ],
                "generationConfig": genConfig
            ]
            let encodedModel = try Self.sanitizedModelID(modelID)
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                throw NetworkAdapterError.invalidURL(modelID)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return req
        }

        // Single unified refund-on-error guard covering transport, extraction, JSON decode, and schema bounds
        do {
            let res: HTTPResponseData
            do {
                res = try await sendHandling429(try makeRequest(includeThinking: true, includeSchema: true), maxRetries: 1)
            } catch NetworkAdapterError.httpStatus(let code, _) where code == 400 {
                // Drop thinkingConfig, responseJsonSchema, AND responseMimeType for non-schema/legacy models
                res = try await sendHandling429(try makeRequest(includeThinking: false, includeSchema: false), maxRetries: 0)
            }

            let text = try extractCandidateText(from: res.data)
            let cleaned = OpenAICompatibleJudgeClient.extractJSONObjectString(from: text)
            guard let jsonData = cleaned.data(using: .utf8) else {
                throw NetworkAdapterError.decodingFailed("Gemini returned non-UTF8 text")
            }
            let judgment = try JSONDecoder().decode(ReflexJudgment.self, from: jsonData)
            guard judgment.isSchemaValid() else {
                throw NetworkAdapterError.decodingFailed("Gemini judgment failed bounds validation")
            }
            AIDailyUsageTracker.pruneStaleKeysIfNeeded(suiteName: suiteName)
            return judgment
        } catch {
            AIDailyUsageTracker.refundSlot(forKey: reservedKey, suiteName: suiteName)
            throw error
        }
    }

    public func summarizeBreakingImpact(
        headline: String,
        affectedAssets: [String],
        apiKey: String,
        dailyLimit: Int,
        modelID: String = GeminiJudgeClient.modelID
    ) async throws -> String {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw NetworkAdapterError.missingAPIKey("Gemini") }
        guard let reservedKey = AIDailyUsageTracker.tryReserveSlotKey(dailyLimit: dailyLimit, suiteName: suiteName) else {
            let used = AIDailyUsageTracker.currentCount(suiteName: suiteName)
            throw NetworkAdapterError.dailyLimitReached("AI (\(used)/\(dailyLimit))")
        }

        let systemPrompt = AIJudgePromptBuilder.breakingImpactSystemInstruction
        let userPrompt = AIJudgePromptBuilder.breakingImpactUserPrompt(
            headline: headline,
            affectedAssets: affectedAssets
        )

        func makeRequest(includeThinking: Bool) throws -> URLRequest {
            var genConfig: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 1024
            ]
            if includeThinking {
                genConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
            }
            let body: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": systemPrompt]]
                ],
                "contents": [["role": "user", "parts": [["text": userPrompt]]]],
                "generationConfig": genConfig
            ]
            let encodedModel = try Self.sanitizedModelID(modelID)
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                throw NetworkAdapterError.invalidURL(modelID)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return req
        }

        do {
            let res: HTTPResponseData
            do {
                res = try await sendHandling429(try makeRequest(includeThinking: true), maxRetries: 1)
            } catch NetworkAdapterError.httpStatus(let code, _) where code == 400 {
                res = try await sendHandling429(try makeRequest(includeThinking: false), maxRetries: 0)
            }
            let summary = try extractCandidateText(from: res.data).trimmingCharacters(in: .whitespacesAndNewlines)
            AIDailyUsageTracker.pruneStaleKeysIfNeeded(suiteName: suiteName)
            return summary
        } catch {
            AIDailyUsageTracker.refundSlot(forKey: reservedKey, suiteName: suiteName)
            throw error
        }
    }

    private func sendHandling429(_ req: URLRequest, maxRetries: Int = 1) async throws -> HTTPResponseData {
        do {
            return try await http.send(req, maxRetries: maxRetries)
        } catch NetworkAdapterError.rateLimited {
            throw AIProviderError.rateLimited(provider: "Google Gemini")
        } catch NetworkAdapterError.httpStatus(let code, _) where code == 429 {
            throw AIProviderError.rateLimited(provider: "Google Gemini")
        }
    }

    private func extractCandidateText(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]]
        else {
            throw NetworkAdapterError.decodingFailed("Gemini candidate content missing")
        }
        var combined = ""
        for part in parts {
            if let isThought = part["thought"] as? Bool, isThought { continue }
            if let text = part["text"] as? String, !text.isEmpty {
                combined += text
            }
        }
        if !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return combined
        }
        throw NetworkAdapterError.decodingFailed("Gemini text part empty")
    }
}
