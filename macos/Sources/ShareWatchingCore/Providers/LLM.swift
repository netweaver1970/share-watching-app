// SPDX-License-Identifier: Apache-2.0
// Language models for the advisor: Anthropic (Claude), OpenAI, Google Gemini, Mistral, or a local
// Ollama model. Plain HTTPS calls (there is no official Swift SDK); the API key comes from the
// Keychain and is never logged or put in an error message.
import Foundation

public enum LLMKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case anthropic = "Anthropic (Claude)"
    case openAI = "OpenAI"
    case gemini = "Google Gemini"
    case mistral = "Mistral"
    case ollama = "Ollama (local)"
    public var id: String { rawValue }

    public var defaultModel: String {
        switch self {
        case .anthropic: "claude-opus-5-5"
        case .openAI: "gpt-5"
        case .gemini: "gemini-2.5-pro"
        case .mistral: "mistral-large-latest"
        case .ollama: "llama3.1"
        }
    }

    public var needsKey: Bool { self != .ollama }
    /// Keychain account of the key.
    public var keyAccount: String { "llm." + String(describing: self) }
    public var keyPage: String {
        switch self {
        case .anthropic: "https://platform.claude.com/settings/keys"
        case .openAI: "https://platform.openai.com/api-keys"
        case .gemini: "https://aistudio.google.com/apikey"
        case .mistral: "https://console.mistral.ai/api-keys"
        case .ollama: "https://ollama.com/download"
        }
    }
}

public struct LLMSettings: Codable, Hashable, Sendable {
    public var kind: LLMKind = .anthropic
    /// Model per provider (empty = the provider's default).
    public var models: [String: String] = [:]
    /// Ollama's address.
    public var ollamaURL = "http://localhost:11434"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(LLMKind.self, forKey: .kind)) ?? .anthropic
        models = (try? c.decodeIfPresent([String: String].self, forKey: .models)) ?? [:]
        ollamaURL = try c.decodeIfPresent(String.self, forKey: .ollamaURL) ?? "http://localhost:11434"
    }

    public func model(_ k: LLMKind) -> String {
        let m = models[k.rawValue]?.trimmingCharacters(in: .whitespaces) ?? ""
        return m.isEmpty ? k.defaultModel : m
    }
}

public enum LLMError: LocalizedError, Equatable {
    case noKey(String)
    case http(Int, String)
    case refused(String)
    case truncated
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .noKey(let p): "No API key for \(p). Add one in Settings → Advisor."
        case .http(let s, let m): "The model's service answered \(s)\(m.isEmpty ? "" : ": " + m)"
        case .refused(let why): "The model declined to answer" + (why.isEmpty ? "." : ": " + why)
        case .truncated: "The answer was cut off (it hit the length limit)."
        case .badResponse(let m): "Unexpected answer from the model's service: \(m)"
        }
    }
}

public struct LLMAnswer: Sendable {
    public var text: String
    /// The model that answered (it can differ from the one asked, after a fallback).
    public var model: String
}

public enum LLMClient {
    /// One question, one answer. `key` is the provider's API key (nil for Ollama).
    public static func complete(system: String, user: String, settings: LLMSettings, key: String?,
                                fetch: HTTPFetcher = HTTP.live) async throws -> LLMAnswer {
        let kind = settings.kind
        let model = settings.model(kind)
        if kind.needsKey && (key ?? "").isEmpty { throw LLMError.noKey(kind.rawValue) }
        let key = key ?? ""
        let req: URLRequest
        switch kind {
        case .anthropic:
            // Messages API, API version 2026-10-21 (no sampling parameters). Thinking is adaptive
            // by default on current Claude models; effort sets how hard it thinks. A declined
            // request is retried on a fallback model chosen by the server.
            req = try post("https://api.anthropic.com/v1/messages", headers: [
                "x-api-key": key,
                "anthropic-version": "2026-10-21",
                "anthropic-beta": "server-side-fallback-2026-07-01",
            ], body: [
                "model": model,
                "max_tokens": 16000,
                "system": system,
                "messages": [["role": "user", "content": user]],
                "output_config": ["effort": "high"],
                "fallbacks": "default",
            ])
        case .openAI, .mistral:
            let url = kind == .openAI ? "https://api.openai.com/v1/chat/completions" : "https://api.mistral.ai/v1/chat/completions"
            req = try post(url, headers: ["Authorization": "Bearer " + key], body: [
                "model": model,
                "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
                "response_format": ["type": "json_object"],
            ])
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            req = try post("https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent",
                           headers: ["x-goog-api-key": key], body: [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]]],
                "generationConfig": ["responseMimeType": "application/json"],
            ])
        case .ollama:
            let base = settings.ollamaURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            req = try post(base + "/api/chat", headers: [:], body: [
                "model": model,
                "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
                "stream": false,
                "format": "json",
            ])
        }
        let (data, status) = try await fetch(req)
        guard (200..<300).contains(status) else { throw LLMError.http(status, message(data, redact: key)) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.badResponse(String(decoding: data.prefix(200), as: UTF8.self))
        }
        return try read(obj, kind: kind, model: model)
    }

    static func post(_ url: String, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        guard let u = URL(string: url) else { throw LLMError.badResponse("bad address \(url)") }
        // Long answers with thinking can take a few minutes.
        var r = URLRequest(url: u, timeoutInterval: 600)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    /// The error text of a failed call, without the key.
    static func message(_ data: Data, redact key: String) -> String {
        var m: String
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let e = o["error"]
            m = (e as? [String: Any])?["message"] as? String ?? e as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
        } else {
            m = String(decoding: data.prefix(300), as: UTF8.self)
        }
        if !key.isEmpty { m = m.replacingOccurrences(of: key, with: "<redacted>") }
        return m.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func read(_ o: [String: Any], kind: LLMKind, model: String) throws -> LLMAnswer {
        switch kind {
        case .anthropic:
            let stop = o["stop_reason"] as? String
            if stop == "refusal" {
                let d = o["stop_details"] as? [String: Any]
                throw LLMError.refused(d?["explanation"] as? String ?? "")
            }
            let blocks = o["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if stop == "max_tokens" && text.isEmpty { throw LLMError.truncated }
            guard !text.isEmpty else { throw LLMError.badResponse("no text in the answer") }
            return LLMAnswer(text: text, model: o["model"] as? String ?? model)
        case .openAI, .mistral:
            let choice = (o["choices"] as? [[String: Any]])?.first
            let msg = choice?["message"] as? [String: Any]
            if let r = msg?["refusal"] as? String, !r.isEmpty { throw LLMError.refused(r) }
            guard let text = msg?["content"] as? String, !text.isEmpty else {
                if choice?["finish_reason"] as? String == "length" { throw LLMError.truncated }
                throw LLMError.badResponse("no text in the answer")
            }
            return LLMAnswer(text: text, model: o["model"] as? String ?? model)
        case .gemini:
            let cand = (o["candidates"] as? [[String: Any]])?.first
            let parts = (cand?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else {
                let reason = cand?["finishReason"] as? String ?? ((o["promptFeedback"] as? [String: Any])?["blockReason"] as? String ?? "")
                if reason == "MAX_TOKENS" { throw LLMError.truncated }
                if !reason.isEmpty { throw LLMError.refused(reason) }
                throw LLMError.badResponse("no text in the answer")
            }
            return LLMAnswer(text: text, model: o["modelVersion"] as? String ?? model)
        case .ollama:
            guard let text = (o["message"] as? [String: Any])?["content"] as? String, !text.isEmpty else {
                throw LLMError.badResponse(o["error"] as? String ?? "no text in the answer")
            }
            return LLMAnswer(text: text, model: o["model"] as? String ?? model)
        }
    }
}
