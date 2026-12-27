import Foundation

/// The four ways AIs are asked over HTTP.
enum AIWire {
    /// OpenAI's Responses, for a ChatGPT plan and for an OpenAI key.
    case responses
    /// OpenAI's older chat format, which most other servers speak.
    case chat
    /// Claude's Messages.
    case messages
    /// Ollama's own: only there can the room for the question be set.
    case ollama

    var path: String {
        switch self {
        case .responses: return "responses"
        case .chat: return "chat/completions"
        case .messages: return "messages"
        case .ollama: return "api/chat"
        }
    }

    func body(_ q: AIQuestion, model: String) -> [String: Any] {
        let said: [[String: Any]] = q.messages.map { ["role": $0.fromPerson ? "user" : "assistant", "content": $0.text] }
        switch self {
        case .responses:
            return ["model": model, "instructions": q.instructions, "input": said, "store": false, "stream": true]
        case .chat:
            return ["model": model, "messages": [["role": "system", "content": q.instructions]] + said, "stream": true]
        case .messages:
            return ["model": model, "max_tokens": 16000, "system": q.instructions, "messages": said, "stream": true,
                    "output_config": ["format": ["type": "json_schema", "schema": AIAnswer.schema]]]
        case .ollama:
            return ["model": model, "messages": [["role": "system", "content": q.instructions]] + said, "stream": true,
                    "format": AIAnswer.schema, "options": ["num_ctx": 8192, "temperature": q.again ? 0.6 : 0.2]]
        }
    }
}

/// Puts an answer together from the lines it comes in.
struct AIStream {
    let wire: AIWire
    private var text = ""
    private var finished = false
    private var problem: AIProblem?
    /// More than any explanation needs: a server that never stops is cut off.
    static let limit = 200_000

    init(_ w: AIWire) { wire = w }

    mutating func take(_ line: String) {
        guard text.utf8.count < Self.limit else { problem = .unclear; return }
        var s = Substring(line)
        if wire != .ollama {
            guard s.hasPrefix("data:") else { return }
            s = s.dropFirst(5).drop { $0 == " " }
            if s == "[DONE]" { finished = true; return }
        }
        guard let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return }
        if let e = o["error"] as? [String: Any], problem == nil {
            problem = [e["code"], e["type"]].compactMap { $0 as? String }.compactMap(AIEngine.named).first ?? .busy
            return
        }
        switch wire {
        case .responses: responses(o)
        case .chat: chat(o)
        case .messages: messages(o)
        case .ollama:
            if o["error"] is String { problem = .noModel; return }
            text += (o["message"] as? [String: Any])?["content"] as? String ?? ""
            if o["done"] as? Bool == true { finished = true }
        }
    }

    private mutating func responses(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "response.output_text.delta": text += o["delta"] as? String ?? ""
        case "response.refusal.delta": problem = .declined
        case "response.completed": finished = true
        case "response.failed", "error":
            let e = (o["response"] as? [String: Any])?["error"] as? [String: Any]
            problem = ((e?["code"] ?? o["code"]) as? String).flatMap(AIEngine.named) ?? .busy
        case "response.incomplete": problem = .unclear
        default: break
        }
    }

    private mutating func chat(_ o: [String: Any]) {
        guard let c = (o["choices"] as? [[String: Any]])?.first else { return }
        text += (c["delta"] as? [String: Any])?["content"] as? String ?? ""
        switch c["finish_reason"] as? String {
        case nil: break
        case "content_filter": problem = .declined
        case "length": problem = .unclear
        default: finished = true
        }
    }

    private mutating func messages(_ o: [String: Any]) {
        let d = o["delta"] as? [String: Any]
        switch o["type"] as? String {
        case "content_block_delta": if d?["type"] as? String == "text_delta" { text += d?["text"] as? String ?? "" }
        case "message_delta":
            switch d?["stop_reason"] as? String {
            case "refusal": problem = .declined
            case "max_tokens", "schema_enforcement_failed", "model_context_window_exceeded": problem = .unclear
            default: break
            }
        case "message_stop": finished = true
        default: break
        }
    }

    /// The whole answer, and only a whole one.
    func result() throws -> String {
        if let problem { throw problem }
        guard finished, !text.isEmpty else { throw AIProblem.unclear }
        return text
    }
}
