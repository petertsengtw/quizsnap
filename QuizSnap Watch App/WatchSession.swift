import Foundation
import Combine
import WatchConnectivity
import WatchKit

/// 接收 iPhone 傳來的答案
@MainActor
final class WatchSession: NSObject, ObservableObject, WCSessionDelegate {
    @Published var answer = ""
    @Published var receivedAt: Date?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func apply(text: String, time: Date) {
        // 同一筆可能從兩個管道各到一次，只處理較新的
        if let current = receivedAt, time <= current { return }
        answer = text
        receivedAt = time
        WKInterfaceDevice.current().play(.notification)
    }

    nonisolated private func forward(_ payload: [String: Any]) {
        guard let text = payload["answer"] as? String else { return }
        let seconds = payload["time"] as? TimeInterval ?? Date().timeIntervalSince1970
        let time = Date(timeIntervalSince1970: seconds)
        Task { @MainActor in
            self.apply(text: text, time: time)
        }
    }

    // MARK: - WCSessionDelegate
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        // 打開 app 時讀出最後一筆
        forward(session.receivedApplicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        forward(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        forward(applicationContext)
    }
}
