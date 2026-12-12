import SwiftUI
import UIKit
import PhotosUI

struct ContentView: View {
    // 存在 Keychain（見 APIKeyStore），畫面出現時載入
    @State private var apiKey = ""

    @State private var showCamera = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var photos: [UIImage] = []

    /// 一次最多送幾張：張數越多，請求越大、解題越久
    private let maxPhotoCount = 10
    /// 正在讀取、縮小照片（還沒交給 SolveService）
    @State private var isPreparing = false

    /// 解題狀態與答案由 SolveService 管理：請求在背景 URLSession 執行，鎖螢幕也能跑完
    private let solver = SolveService.shared
    private var isWorking: Bool { isPreparing || solver.isWorking }

    /// 導覽路徑：主畫面 → 歷史紀錄 → 某一筆紀錄
    @State private var path = NavigationPath()

    private enum Route: Hashable {
        case history
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Anthropic API Key") {
                    SecureField("sk-ant-...", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Button {
                        showCamera = true
                    } label: {
                        Label("拍題目", systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(apiKey.isEmpty || isWorking)

                    // .ordered：照使用者點選的順序回傳，並在縮圖上顯示編號
                    PhotosPicker(selection: $pickerItems,
                                 maxSelectionCount: maxPhotoCount,
                                 selectionBehavior: .ordered,
                                 matching: .images) {
                        Label("從相簿選擇（最多 \(maxPhotoCount) 張）", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(apiKey.isEmpty || isWorking)
                } footer: {
                    Text("送出後鎖定 iPhone，答案會以通知顯示在 Apple Watch 上。")
                }

                if !photos.isEmpty {
                    Section(photos.count > 1 ? "題目（\(photos.count) 張）" : "題目") {
                        if photos.count == 1, let photo = photos.first {
                            Image(uiImage: photo)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 240)
                        } else {
                            // 多張時橫向捲動，左上角標示照片編號（對應答案裡的「照片 N」）
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(photos.indices, id: \.self) { index in
                                        Image(uiImage: photos[index])
                                            .resizable()
                                            .scaledToFit()
                                            .frame(height: 160)
                                            .overlay(alignment: .topLeading) {
                                                Text("\(index + 1)")
                                                    .font(.caption.bold())
                                                    .padding(4)
                                                    .background(.thinMaterial, in: .circle)
                                                    .padding(4)
                                            }
                                    }
                                }
                            }
                        }
                    }
                }

                if isWorking {
                    Section { ProgressView("Claude 解題中…") }
                }

                if !solver.answer.isEmpty {
                    Section("答案") {
                        Text(solver.answer).textSelection(.enabled)
                    }

                    ResendToWatchSection(answer: solver.answer)
                        .disabled(isWorking)
                }

                if !solver.errorText.isEmpty {
                    Section("錯誤") {
                        Text(solver.errorText).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("QuizSnap")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        path.append(Route.history)
                    } label: {
                        Label("歷史紀錄", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
            // 所有頁面都由這個 NavigationStack 的 path 統一管理。
            // 不要在工具列用 NavigationLink { 畫面 } 這種寫法：它和下一層的 NavigationLink(value:)
            // 混用時，進入詳細頁會馬上被彈回列表。
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .history:
                    HistoryView()
                }
            }
            .navigationDestination(for: HistoryEntry.self) { entry in
                HistoryDetailView(entry: entry)
            }
            .onAppear {
                apiKey = APIKeyStore.load()
            }
            .onChange(of: apiKey) { _, newValue in
                APIKeyStore.save(newValue)
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(
                    onPick: { image in startSolving { ([image], 0) } },
                    onDismiss: { showCamera = false }
                )
                .ignoresSafeArea()
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                pickerItems = []   // 清掉選擇，下次選同樣的照片也會觸發
                startSolving {
                    // 依選取順序逐張讀取；讀不到的略過並計數
                    var images: [UIImage] = []
                    var failed = 0
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let image = await Self.downsampled(data) {
                            images.append(image)
                        } else {
                            failed += 1
                        }
                    }
                    return (images, failed)
                }
            }
        }
    }

    /// 解碼並縮小照片（在背景執行緒），避免多張原圖同時佔用大量記憶體或卡住畫面
    @concurrent
    private nonisolated static func downsampled(_ data: Data) async -> UIImage? {
        UIImage(data: data)?.resized(maxSide: 1568)
    }

    /// 開始一次解題：讀取照片後交給 SolveService 的背景 session。
    /// 立刻把 isPreparing 設為 true，避免在讀取照片期間又觸發第二次。
    /// loadImages 回傳成功讀到的照片與讀取失敗的張數。
    private func startSolving(loadImages: @escaping () async -> (images: [UIImage], failed: Int)) {
        guard !isWorking else { return }
        isPreparing = true
        solver.errorText = ""

        Task {
            // 讀照片、編碼的這幾秒若剛好鎖螢幕，向系統要一點時間把請求交出去；
            // 交給背景 session 之後就不受 App 背景時間限制了
            let backgroundTask = BackgroundTaskToken(name: "prepare") {}
            defer {
                backgroundTask.end()
                isPreparing = false
            }

            let (images, failed) = await loadImages()
            guard !images.isEmpty else {
                solver.errorText = "無法讀取照片"
                return
            }
            photos = images
            await solver.submit(images: images,
                                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
            // 部分照片讀不到時仍會解其他張，但要讓使用者知道
            if failed > 0 && solver.errorText.isEmpty {
                solver.errorText = "有 \(failed) 張照片無法讀取，已略過"
            }
        }
    }
}

/// 「重新傳送到手錶」按鈕：把答案重新以通知送到手錶，不用再送一次題目給 Claude。
/// iPhone 解鎖時通知不會轉到手錶，所以延遲送出，讓使用者先鎖上 iPhone。
/// 主畫面與歷史紀錄詳細頁共用。
struct ResendToWatchSection: View {
    let answer: String
    @State private var notice: String?
    /// 延遲幾秒送出，讓使用者有時間鎖上 iPhone
    private let delay: TimeInterval = 5

    var body: some View {
        Section {
            Button {
                resend()
            } label: {
                Label("重新傳送到手錶", systemImage: "applewatch.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
            }
        } footer: {
            Text(notice ?? "按下後請在 \(Int(delay)) 秒內鎖定 iPhone，通知才會轉到手錶。")
        }
    }

    private func resend() {
        Task {
            await AnswerNotifier.postAnswer(answer, delay: delay)
            PhoneSession.shared.send(answer: answer)   // 若有裝手錶 app 也一併同步
            notice = "已排程，\(Int(delay)) 秒後送出。請現在鎖定 iPhone。"
            try? await Task.sleep(for: .seconds(delay + 3))
            notice = nil
        }
    }
}

/// 包裝 UIKit 背景任務，確保 endBackgroundTask 只會呼叫一次
final class BackgroundTaskToken {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String, onExpire: @escaping @MainActor @Sendable () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            onExpire()
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// 呼叫系統相機
struct CameraPicker: UIViewControllerRepresentable {
    var onPick: (UIImage) -> Void
    /// 由呼叫端負責關閉畫面（例如把 showCamera 設回 false），
    /// 避免在 Coordinator 裡讀取過期的 @Environment(\.dismiss)
    var onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onPick(image)
            }
            parent.onDismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onDismiss()
        }
    }
}
