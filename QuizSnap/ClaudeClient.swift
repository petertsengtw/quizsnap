import Foundation
import UIKit

nonisolated enum ClaudeError: LocalizedError {
    case badImage
    case http(Int, String)
    case emptyAnswer(String)
    case truncatedEmpty
    case refused

    var errorDescription: String? {
        switch self {
        case .badImage: return "無法處理照片"
        case .http(let code, let message): return "API 錯誤 \(code)：\(message)"
        case .emptyAnswer(let detail): return "Claude 沒有回傳文字（\(detail)）"
        case .truncatedEmpty: return "回答長度超過上限，請改拍較少題目再試"
        case .refused: return "Claude 無法回答這張照片的內容"
        }
    }
}

/// 組 Claude Messages API 請求、解析回應。
/// 實際的網路傳輸交給 SolveService 的背景 URLSession，鎖螢幕後也能跑完。
/// 標成 nonisolated + @concurrent，讓縮圖、JPEG 壓縮、Base64 與 JSON 編碼都在背景執行緒跑，
/// 不會卡住主執行緒（專案預設 actor 隔離是 MainActor）。
nonisolated struct ClaudeClient {
    let apiKey: String
    var model = "claude-opus-5-5"
    /// 思考深度：low 最快、high 最準。Opus 5.5 預設 medium，這裡明確寫出來方便調整。
    var effort = "medium"
    /// 思考與答案共用這個上限；太小會讓多題或長計算被截斷
    var maxTokens = 16000

    /// 值得重試的狀態碼：速率限制、伺服器錯誤、過載
    static func isRetryable(status: Int) -> Bool {
        [429, 500, 502, 503, 529].contains(status)
    }

    // 選擇題、是非題只給答案；計算題給過程再給答案。
    // 每題都有一行「答案：」，通知摘要（AnswerNotifier.summary）靠這一行挑出答案。
    private let systemPrompt = """
        你是讀書助手。使用者會傳來一張題目的照片，用來自學與對答案。
        請用繁體中文回答，規則如下：
        1. 照片裡有多題時，依題號逐題回答，每題以「第 N 題」單獨一行開頭。
        2. 選擇題（單選或多選）與是非題：只寫一行「答案：」加上答案，不要解釋，也不要過程。
           單選寫選項代號與內容，例如「答案：(B) √34」；多選列出所有正確選項，例如「答案：(A)(C)(D)」；是非題寫「答案：○」或「答案：×」。
        3. 計算題：先逐行列出計算過程（使用的公式、代入的數字、每一步的中間結果），最後一行寫「答案：」加上最終答案。只寫算式，不要文字說明。
        4. 其他題型：只寫一行「答案：」加上答案，不要解釋。
        5. 如果照片模糊或看不到題目，請直接說明看不清楚哪裡。
        6. 不要使用 Markdown 表格、標題或 LaTeX；算式用一般文字書寫，例如 √34、C(7,2)、(18-16.6)/(36-16.6)。
        7. 有多張照片時，依照片順序作答，每張照片的題目都要回答。若不同照片的題號重複，題號行寫成「照片 N 第 M 題」。
        """

    // MARK: - Request

    /// 建立請求。body 另外回傳：背景 URLSession 只能從檔案上傳，不能直接帶 httpBody。
    @concurrent
    func makeRequest(images: [UIImage]) async throws -> (request: URLRequest, body: Data) {
        // 多張照片時在每張前面加「照片 N：」標籤，讓 Claude 能對應照片順序
        var content: [[String: Any]] = []
        for (index, image) in images.enumerated() {
            guard let jpeg = image.resized(maxSide: 1568).jpegData(compressionQuality: 0.8) else {
                throw ClaudeError.badImage
            }
            if images.count > 1 {
                content.append(["type": "text", "text": "照片 \(index + 1)："])
            }
            content.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": jpeg.base64EncodedString()
                ]
            ])
        }
        content.append([
            "type": "text",
            "text": images.count > 1 ? "請依照片順序解出所有題目。" : "請解這題。"
        ])

        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "output_config": ["effort": effort],
            // 若 Opus 5.5 的安全機制誤擋，伺服器會自動改用備援模型重跑同一個請求
            "fallbacks": "default",
            "system": systemPrompt,
            "messages": [[
                "role": "user",
                "content": content
            ]]
        ]

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        return (request, try JSONSerialization.data(withJSONObject: body))
    }

    /// 依 HTTP 狀態碼解析回應：200 取出答案文字，其他狀態拋出可讀的錯誤
    static func parseResponse(status: Int, data: Data) throws -> String {
        guard status == 200 else {
            throw ClaudeError.http(status, errorMessage(status: status, data: data))
        }
        return try parseReply(data)
    }

    // MARK: - Response

    private struct Reply: Decodable {
        struct Block: Decodable { let type: String; let text: String? }
        let content: [Block]
        let stop_reason: String?
        let model: String?
    }

    private struct APIErrorBody: Decodable {
        struct Detail: Decodable { let type: String; let message: String }
        let error: Detail
    }

    private static func parseReply(_ data: Data) throws -> String {
        #if DEBUG
        // 除錯用：在 Xcode 主控台印出原始回應（不含 API Key）
        print("[ClaudeClient] raw response:", String(data: data, encoding: .utf8) ?? "<non-UTF8>")
        #endif

        let reply = try JSONDecoder().decode(Reply.self, from: data)

        // 安全機制拒答時 HTTP 仍是 200，必須看 stop_reason
        if reply.stop_reason == "refusal" { throw ClaudeError.refused }

        // 只取文字區塊；thinking、fallback 等其他區塊略過
        let text = reply.content
            .compactMap { $0.type == "text" ? $0.text : nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if reply.stop_reason == "max_tokens" {
            // 有部分答案就照樣回傳並標註；完全沒有文字代表額度全用在思考上
            guard !text.isEmpty else { throw ClaudeError.truncatedEmpty }
            return text + "\n\n（回答過長，已被截斷）"
        }

        guard !text.isEmpty else {
            // 把收到的內容摘要帶進錯誤訊息，方便判斷原因
            let types = reply.content.map(\.type).joined(separator: ",")
            let detail = "stop_reason=\(reply.stop_reason ?? "nil")，model=\(reply.model ?? "nil")，blocks=[\(types)]"
            throw ClaudeError.emptyAnswer(detail)
        }
        return text
    }

    /// 把 API 的 JSON 錯誤轉成適合在手錶上閱讀的短句
    private static func errorMessage(status: Int, data: Data) -> String {
        switch status {
        case 401: return "API Key 無效"
        case 429: return "請求太頻繁，請稍後再試"
        case 529: return "伺服器忙碌，請稍後再試"
        default: break
        }
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
            return body.error.message
        }
        return String(data: data, encoding: .utf8)?.prefix(200).description ?? "未知錯誤"
    }
}

extension UIImage {
    /// 把長邊縮到 maxSide 以內，減少上傳量與費用
    nonisolated func resized(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
