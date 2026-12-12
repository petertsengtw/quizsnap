import SwiftUI
import UserNotifications
import os

@main
struct QuizSnapApp: App {
    init() {
        PhoneSession.shared.activate()
        AnswerNotifier.requestPermission()
        // 啟動時就建立背景 session，App 被系統重新啟動時才能接回進行中的請求
        _ = SolveService.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        // 解題請求完成時，系統會在背景喚醒 App 並執行這裡
        .backgroundTask(.urlSession(SolveService.sessionIdentifier)) {
            await SolveService.shared.handleBackgroundEvents()
        }
    }
}

/// 用本機通知送出答案：iPhone 鎖定時，通知會自動轉到 Apple Watch
enum AnswerNotifier {
    static func requestPermission() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(answer: String) {
        let content = UNMutableNotificationContent()
        content.title = "QuizSnap 答案"
        content.body = answer
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content,
                                            trigger: nil) // 立即送出
        UNUserNotificationCenter.current().add(request)
    }

    /// 每則通知內文的字數上限。手錶通知太長會被系統截斷；
    /// 若實際在手錶上仍被截斷就調小，覺得則數太多就調大。
    static let maxBodyLength = 120

    /// 把完整答案拆成多則短通知送出：先依「第 N 題」切成每題一則，
    /// 單題仍超過上限時再切成「第 N 題（1/2）」「第 N 題（2/2）」。
    /// - Parameter delay: 延遲幾秒才送出。iPhone 解鎖時通知不會轉到手錶，
    ///   所以從 App 裡「重新傳送」時要延遲，讓使用者有時間鎖上 iPhone。
    static func postAnswer(_ answer: String, delay: TimeInterval = 0) async {
        let parts = notificationParts(of: answer, maxLength: maxBodyLength)
        let center = UNUserNotificationCenter.current()
        // 同一次解題的通知歸成同一組
        let thread = UUID().uuidString

        // 依題號順序送出：第 1 題最先送達（實測手錶上這樣才會跟 iPhone 上的答案順序一致）。
        // 只有第一則響鈴／震動，避免手錶連續震好幾下。
        for (index, part) in parts.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = part.title
            content.body = part.body
            content.threadIdentifier = thread
            content.sound = index == 0 ? .default : nil

            // 延遲送出時，每則再錯開 0.5 秒，確保依題號順序到達
            let trigger: UNNotificationTrigger? = delay > 0
                ? UNTimeIntervalNotificationTrigger(timeInterval: delay + Double(index) * 0.5,
                                                    repeats: false)
                : nil

            let request = UNNotificationRequest(identifier: UUID().uuidString,
                                                content: content,
                                                trigger: trigger)
            // 逐則等待加入完成，讓送達時間依序排列
            do {
                try await center.add(request)
            } catch {
                solveLog.error("notification add failed: \(error.localizedDescription)")
            }
        }

        let settings = await center.notificationSettings()
        solveLog.notice("posted \(parts.count) notification(s), authorization \(settings.authorizationStatus.rawValue), alert \(settings.alertSetting.rawValue)")
    }

    /// 拆成 (標題, 內文) 清單，每則內文都不超過 maxLength 字
    nonisolated static func notificationParts(of answer: String, maxLength: Int) -> [(title: String, body: String)] {
        var parts: [(title: String, body: String)] = []

        for section in sections(of: answer) {
            let base = section.heading ?? "QuizSnap 答案"
            let chunks = chunks(of: section.body, maxLength: maxLength)

            if chunks.isEmpty {
                // 只有題號沒有內容時，仍送出標題，避免漏題
                if section.heading != nil { parts.append((base, "")) }
                continue
            }
            for (index, chunk) in chunks.enumerated() {
                let title = chunks.count > 1 ? "\(base)（\(index + 1)/\(chunks.count)）" : base
                parts.append((title, chunk))
            }
        }
        return parts
    }

    /// 依題號行切段。題號行是 system prompt 規定的「第 N 題」或「照片 N 第 M 題」單獨一行。
    /// 第一個題號前的文字（例如「照片模糊」的說明）自成一段、沒有題號。
    private nonisolated static func sections(of answer: String) -> [(heading: String?, body: String)] {
        var sections: [(heading: String?, body: String)] = []
        var heading: String?
        var lines: [String] = []

        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if heading != nil || !body.isEmpty {
                sections.append((heading, body))
            }
            lines = []
        }

        for rawLine in answer.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            // 容許題號後面多一個冒號，例如「第 1 題：」
            let candidate = line.trimmingCharacters(in: CharacterSet(charactersIn: ":："))
            if candidate.contains("第") && candidate.hasSuffix("題") && candidate.count <= 15 {
                flush()
                heading = candidate
            } else {
                lines.append(line)
            }
        }
        flush()
        return sections
    }

    /// 以「行」為單位把內文裝進不超過 maxLength 字的區塊；單一行就超過上限時才硬切。
    private nonisolated static func chunks(of body: String, maxLength: Int) -> [String] {
        var result: [String] = []
        var current = ""

        for rawLine in body.split(whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }

            while line.count > maxLength {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                result.append(String(line.prefix(maxLength)))
                line = String(line.dropFirst(maxLength))
            }

            if current.isEmpty {
                current = line
            } else if current.count + 1 + line.count <= maxLength {
                current += "\n" + line
            } else {
                result.append(current)
                current = line
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
