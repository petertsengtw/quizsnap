import SwiftUI

struct WatchContentView: View {
    @EnvironmentObject private var session: WatchSession

    var body: some View {
        ScrollView {
            if session.answer.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                        .font(.largeTitle)
                    Text("在 iPhone 上拍題目，答案會出現在這裡")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 20)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let time = session.receivedAt {
                        Text(time, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(session.answer)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle("QuizSnap")
    }
}
