import Foundation

/// Lists realtime models from each provider so Settings and `ask.live.model`
/// are filled from the provider, never from a name in code.
public enum LiveModelCatalog {
    public static func listModels(
        kind: LiveProviderKind,
        apiKey: String,
        transport: any LiveWebSocketTransport = URLSessionLiveTransport()
    ) async throws -> [BrainModel] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LiveProviderError.missingKey }
        let request: URLRequest
        switch kind {
        case .openAI:
            guard let url = URL(string: "https://api.openai.com/v1/models") else {
                throw LiveProviderError.invalidURL
            }
            request = liveModelRequest(url: url, headers: ["Authorization": "Bearer \(key)"])
        case .gemini:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models") else {
                throw LiveProviderError.invalidURL
            }
            request = liveModelRequest(url: url, headers: ["x-goog-api-key": key])
        }
        let reply = try await transport.httpGet(request)
        if reply.statusCode == 401 || reply.statusCode == 403 {
            throw LiveProviderError.unauthorized
        }
        guard (200..<300).contains(reply.statusCode) else {
            throw LiveProviderError.transport("HTTP \(reply.statusCode)")
        }
        switch kind {
        case .openAI:
            return parseOpenAIModels(reply.body)
        case .gemini:
            return parseGeminiModels(reply.body)
        }
    }

    public static func parseOpenAIModels(_ data: Data) -> [BrainModel] {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let items = root["data"]?.arrayValue
        else { return [] }
        var seen = Set<String>()
        var models: [BrainModel] = []
        for item in items {
            guard let id = item["id"]?.stringValue, !id.isEmpty else { continue }
            guard id.lowercased().contains("realtime") else { continue }
            guard seen.insert(id).inserted else { continue }
            let display = item["display_name"]?.stringValue
                ?? item["displayName"]?.stringValue
                ?? id
            models.append(BrainModel(id: id, displayName: display))
        }
        return models.sorted { $0.id < $1.id }
    }

    public static func parseGeminiModels(_ data: Data) -> [BrainModel] {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let items = root["models"]?.arrayValue
        else { return [] }
        var seen = Set<String>()
        var models: [BrainModel] = []
        for item in items {
            guard let raw = item["name"]?.stringValue, !raw.isEmpty else { continue }
            let methods = item["supportedGenerationMethods"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard methods.contains(where: { $0.lowercased().contains("bidigeneratecontent") }) else { continue }
            let id = raw.hasPrefix("models/") ? String(raw.dropFirst("models/".count)) : raw
            guard seen.insert(id).inserted else { continue }
            let display = item["displayName"]?.stringValue ?? id
            models.append(BrainModel(id: id, displayName: display))
        }
        return models.sorted { $0.id < $1.id }
    }
}
