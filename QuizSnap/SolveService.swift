import Foundation
import UIKit
import Observation
import os

/// 除錯用 log：在 Mac 的「主控台」App 選 iPhone，搜尋 subsystem「QuizSnap」即可看到（不含 API Key）
nonisolated let solveLog = Logger(subsystem: "QuizSnap", category: "solve")

/// 用背景 URLSession 執行解題請求。
/// 請求交給系統在 App 之外執行：鎖螢幕、App 被暫停，甚至被系統終止都會繼續跑；
/// 完成時系統會在背景喚醒 App，由這裡解析結果、送出通知。
@Observable
final class SolveService: NSObject {
    static let shared = SolveService()
    static let sessionIdentifier = "QuizSnap.solve"

    private(set) var isWorking = false
    /// 這次開啟 App 期間解出的答案（只放在記憶體）。
    /// 重新開啟 App 時是空的；舊答案請從歷史紀錄查看。
    private(set) var answer = ""
    var errorText = ""

    @ObservationIgnored private var session: URLSession!
    /// 依 task 累積收到的回應資料
    @ObservationIgnored private var responseData: [Int: Data] = [:]
    /// 正在處理的結果（送通知等），背景喚醒時要等它做完才能讓系統把 App 暫停
    @ObservationIgnored private var resultHandling: Task<Void, Never>?
    @ObservationIgnored private var eventsFinished = false
    @ObservationIgnored private var eventsContinuation: CheckedContinuation<Void, Never>?

    private static let maxRetries = 2
    /// 請求 body 的暫存檔（背景 session 只能從檔案上傳）；一次只會有一個請求
    private static var bodyFileURL: URL {
        URL.cachesDirectory.appending(path: "solve-request.json")
    }

    private override init() {
        super.init()
        // 舊版會把上次答案存在這裡；現在改由歷史紀錄保存，清掉殘留
        UserDefaults.standard.removeObject(forKey: "lastAnswer")

        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false            // 使用者在等答案，請系統立刻執行
        config.sessionSendsLaunchEvents = true    // 完成時在背景喚醒（或重新啟動）App
        // 非串流請求在 Claude 思考期間不會有任何資料傳回，閒置逾時要拉長
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 600
        // delegate 在主執行緒呼叫，可以直接更新畫面狀態
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)

        // App 被系統重新啟動時，接回還在進行中的請求
        Task {
            let pending = await session.allTasks.count
            solveLog.notice("session created, pending tasks: \(pending)")
            if pending > 0 { isWorking = true }
        }
    }

    // MARK: - 送出

    func submit(images: [UIImage], apiKey: String) async {
        guard !isWorking else { return }
        isWorking = true
        errorText = ""
        answer = ""

        do {
            let (request, body) = try await ClaudeClient(apiKey: apiKey).makeRequest(images: images)
            try body.write(to: Self.bodyFileURL, options: .atomic)
            // 先存題目縮圖；解題成功才加入歷史紀錄
            await HistoryStore.shared.beginPending(images: images)
            solveLog.notice("submit: \(images.count) image(s), body \(body.count) bytes")
            startTask(request: request, attempt: 0, delay: 0)
        } catch {
            solveLog.error("submit failed: \(error.localizedDescription)")
            finish(with: .failure(error))
        }
    }

    private func startTask(request: URLRequest, attempt: Int, delay: TimeInterval) {
        let task = session.uploadTask(with: request, fromFile: Self.bodyFileURL)
        task.taskDescription = String(attempt)   // 記錄第幾次重試，App 重新啟動後也讀得到
        if delay > 0 {
            task.earliestBeginDate = Date().addingTimeInterval(delay)
        }
        task.resume()
        solveLog.notice("task \(task.taskIdentifier) started, attempt \(attempt), delay \(delay)s")
    }

    // MARK: - 背景喚醒

    /// 系統為這個 session 在背景喚醒 App 時呼叫（見 QuizSnapApp 的 .backgroundTask）。
    /// 等所有 delegate 事件送達、結果處理完（通知送出）才返回，返回後系統才會再把 App 暫停。
    func handleBackgroundEvents() async {
        solveLog.notice("background wake: waiting for session events")
        if !eventsFinished {
            await withCheckedContinuation { eventsContinuation = $0 }
        }
        eventsFinished = false
        await resultHandling?.value
        solveLog.notice("background wake: done")
    }

    // MARK: - 結果

    private func handleCompletion(task: URLSessionTask, error: Error?) {
        let data = responseData.removeValue(forKey: task.taskIdentifier) ?? Data()
        let http = task.response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        let attempt = Int(task.taskDescription ?? "") ?? 0
        let appState = UIApplication.shared.applicationState == .active ? "foreground" : "background"
        solveLog.notice("task \(task.taskIdentifier) completed: status \(status), \(data.count) bytes, error \(error?.localizedDescription ?? "none"), app \(appState)")

        // 暫時性錯誤：依 retry-after（秒）或遞增間隔重試，最多等 10 秒
        if error == nil, ClaudeClient.isRetryable(status: status), attempt < Self.maxRetries,
           let request = task.originalRequest {
            let suggested = http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
            startTask(request: request,
                      attempt: attempt + 1,
                      delay: min(suggested ?? Double((attempt + 1) * 2), 10))
            return
        }

        if let error {
            finish(with: .failure(error))
        } else {
            finish(with: Result { try ClaudeClient.parseResponse(status: status, data: data) })
        }
    }

    private func finish(with result: Result<String, Error>) {
        resultHandling = Task {
            switch result {
            case .success(let text):
                answer = text
                HistoryStore.shared.commitPending(answer: text)   // 加入歷史紀錄
                await AnswerNotifier.postAnswer(text)    // 依題拆成多則短通知 → 轉到手錶
                PhoneSession.shared.send(answer: text)   // 若有裝手錶 app 也一併送
            case .failure(let error):
                solveLog.error("solve failed: \(error.localizedDescription)")
                HistoryStore.shared.discardPending()
                errorText = error.localizedDescription
                AnswerNotifier.post(answer: "解題失敗：\(error.localizedDescription)")
            }
            isWorking = false
            try? FileManager.default.removeItem(at: Self.bodyFileURL)
        }
    }
}

// MARK: - URLSessionDataDelegate
// delegateQueue 是 .main，所以這些 callback 一定在主執行緒，可以安全地 assumeIsolated。

extension SolveService: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            responseData[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            handleCompletion(task: task, error: error)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            eventsFinished = true
            eventsContinuation?.resume()
            eventsContinuation = nil
        }
    }
}
