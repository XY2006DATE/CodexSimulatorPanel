import Foundation

typealias Object = [String: Any]
typealias Callback = (Object) -> Void

enum Failure: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

enum RPCError: Error { case invalidParams, methodNotFound }

func toolError(_ text: String) -> Object {
    ["isError": true, "content": [["type": "text", "text": text]]]
}

func reply(_ data: Object, meta: Object? = nil, text: String? = nil) -> Object {
    var result: Object = ["structuredContent": data, "content": []]
    if let meta { result["_meta"] = meta }
    if let text { result["content"] = [["type": "text", "text": text]] }
    return result
}

func described(_ data: Object) -> Object {
    let json = try? JSONSerialization.data(withJSONObject: data, options: .withoutEscapingSlashes)
    return reply(data, text: json.flatMap { String(data: $0, encoding: .utf8) })
}

func imageReply(_ jpeg: String) -> Object {
    ["content": [["type": "image", "mimeType": "image/jpeg", "data": jpeg]],
     "structuredContent": ["action": "screenshot"]]
}
