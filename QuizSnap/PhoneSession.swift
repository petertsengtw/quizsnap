import Foundation
import WatchConnectivity

/// 負責把答案從 iPhone 傳到 Apple Watch
@MainActor
final class PhoneSession: NSObject, WCSessionDelegate {
    static let shared = PhoneSession()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(answer: String) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }

        let payload: [String: Any] = [
            "answer": answer,
            "time": Date().timeIntervalSince1970
        ]

        // 手錶 app 開著時：即時送達
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        // 手錶 app 沒開時：保留最新一筆，下次打開就看得到
        try? session.updateApplicationContext(payload)
    }

    // MARK: - WCSessionDelegate
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
