import SwiftUI
import UIKit

/// 歷史紀錄列表：點進去看完整答案、重新傳到手錶；可滑動刪除、編輯模式刪除或全部刪除
struct HistoryView: View {
    private let history = HistoryStore.shared
    @State private var showDeleteAll = false

    var body: some View {
        List {
            ForEach(history.entries) { entry in
                NavigationLink(value: entry) {
                    HistoryRow(entry: entry)
                }
            }
            .onDelete { offsets in
                history.delete(at: offsets)
            }
        }
        .overlay {
            if history.entries.isEmpty {
                ContentUnavailableView("沒有歷史紀錄",
                                       systemImage: "clock",
                                       description: Text("解題完成後，答案會自動保存在這裡。"))
            }
        }
        .navigationTitle("歷史紀錄")
        // 點選後的詳細頁由 ContentView 的 navigationDestination(for: HistoryEntry.self) 負責
        .toolbar {
            if !history.entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("全部刪除", role: .destructive) {
                        showDeleteAll = true
                    }
                }
            }
        }
        .confirmationDialog("要刪除全部 \(history.entries.count) 筆歷史紀錄嗎？",
                            isPresented: $showDeleteAll,
                            titleVisibility: .visible) {
            Button("全部刪除", role: .destructive) {
                history.deleteAll()
            }
        } message: {
            Text("刪除後無法復原。")
        }
    }
}

/// 列表中的一列：第一張題目縮圖、時間、答案開頭
private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
                .frame(width: 56, height: 56)
                .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.date, format: .dateTime.month().day().hour().minute())
                    .font(.subheadline.weight(.semibold))
                Text(preview)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if entry.imageFiles.count > 1 {
                    Text("\(entry.imageFiles.count) 張照片")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let file = entry.imageFiles.first,
           let image = UIImage(contentsOfFile: HistoryStore.shared.imageURL(for: file).path()) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "doc.text")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)
        }
    }

    /// 答案的前幾行（略過空行），方便辨認是哪一份題目
    private var preview: String {
        entry.answer
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .joined(separator: " ")
    }
}

/// 一筆紀錄的詳細內容：題目照片、完整答案、重新傳到手錶、刪除
struct HistoryDetailView: View {
    let entry: HistoryEntry
    @Environment(\.dismiss) private var dismiss
    @State private var images: [UIImage] = []
    @State private var showDelete = false

    var body: some View {
        Form {
            if !images.isEmpty {
                Section(images.count > 1 ? "題目（\(images.count) 張）" : "題目") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(images.indices, id: \.self) { index in
                                Image(uiImage: images[index])
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 240)
                            }
                        }
                    }
                }
            }

            Section("答案") {
                Text(entry.answer).textSelection(.enabled)
            }

            ResendToWatchSection(answer: entry.answer)

            Section {
                Button("刪除這筆紀錄", role: .destructive) {
                    showDelete = true
                }
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(Text(entry.date, format: .dateTime.month().day().hour().minute()))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            images = entry.imageFiles.compactMap {
                UIImage(contentsOfFile: HistoryStore.shared.imageURL(for: $0).path())
            }
        }
        .confirmationDialog("要刪除這筆紀錄嗎？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                HistoryStore.shared.delete(entry)
                dismiss()
            }
        }
    }
}
