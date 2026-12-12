import Foundation
import UIKit
import Observation
import os

/// 一筆解題紀錄
nonisolated struct HistoryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    let answer: String
    /// 題目縮圖的檔名（存在 HistoryStore.directory 底下）
    let imageFiles: [String]
}

/// 保存解題歷史：答案存在 history.json，題目縮圖存成 JPEG 檔。
/// 全部放在 Application Support/History，只存在這台 iPhone。
@Observable
final class HistoryStore {
    static let shared = HistoryStore()
    /// 最多保存幾筆，超過時自動刪除最舊的
    static let maxEntries = 100

    /// 新的在前
    private(set) var entries: [HistoryEntry] = []

    @ObservationIgnored let directory: URL
    private var indexURL: URL { directory.appending(path: "history.json") }

    /// 送出題目時先存好縮圖，等 Claude 回覆成功才正式加入歷史。
    /// 存在 UserDefaults，App 在背景被系統重新啟動後也接得回來。
    private nonisolated struct Pending: Codable {
        let id: UUID
        let imageFiles: [String]
    }
    private static let pendingKey = "pendingHistoryEntry"

    private init() {
        directory = URL.applicationSupportDirectory.appending(path: "History", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    func imageURL(for file: String) -> URL {
        directory.appending(path: file)
    }

    // MARK: - 解題流程

    /// 送出題目時呼叫：先把題目縮圖存起來
    func beginPending(images: [UIImage]) async {
        discardPending()   // 清掉上一次沒完成的殘留
        let id = UUID()
        let files = await Self.saveThumbnails(images, id: id, to: directory)
        let pending = Pending(id: id, imageFiles: files)
        UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: Self.pendingKey)
    }

    /// 解題成功時呼叫：把答案與縮圖加入歷史
    func commitPending(answer: String) {
        let pending = loadPending()
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)

        let entry = HistoryEntry(id: pending?.id ?? UUID(),
                                 date: .now,
                                 answer: answer,
                                 imageFiles: pending?.imageFiles ?? [])
        entries.insert(entry, at: 0)

        // 超過上限時刪掉最舊的（連同縮圖檔）
        while entries.count > Self.maxEntries {
            removeFiles(of: entries.removeLast())
        }
        save()
    }

    /// 解題失敗時呼叫：刪掉先存的縮圖
    func discardPending() {
        guard let pending = loadPending() else { return }
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
        for file in pending.imageFiles {
            try? FileManager.default.removeItem(at: imageURL(for: file))
        }
    }

    // MARK: - 刪除

    func delete(_ entry: HistoryEntry) {
        delete(ids: [entry.id])
    }

    func delete(at offsets: IndexSet) {
        delete(ids: Set(offsets.map { entries[$0].id }))
    }

    func deleteAll() {
        delete(ids: Set(entries.map(\.id)))
    }

    private func delete(ids: Set<UUID>) {
        let removed = entries.filter { ids.contains($0.id) }
        entries.removeAll { ids.contains($0.id) }
        removed.forEach(removeFiles)
        save()
    }

    private func removeFiles(of entry: HistoryEntry) {
        for file in entry.imageFiles {
            try? FileManager.default.removeItem(at: imageURL(for: file))
        }
    }

    // MARK: - 讀寫

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return }
        entries = saved
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            solveLog.error("history save failed: \(error.localizedDescription)")
        }
    }

    private func loadPending() -> Pending? {
        guard let data = UserDefaults.standard.data(forKey: Self.pendingKey) else { return nil }
        return try? JSONDecoder().decode(Pending.self, from: data)
    }

    /// 在背景執行緒把題目縮小存檔（長邊 800px，足以看清題目又不佔太多空間）
    @concurrent
    private nonisolated static func saveThumbnails(_ images: [UIImage], id: UUID, to directory: URL) async -> [String] {
        var files: [String] = []
        for (index, image) in images.enumerated() {
            guard let data = image.resized(maxSide: 800).jpegData(compressionQuality: 0.6) else { continue }
            let name = "\(id.uuidString)-\(index).jpg"
            do {
                try data.write(to: directory.appending(path: name), options: .atomic)
                files.append(name)
            } catch {
                solveLog.error("thumbnail save failed: \(error.localizedDescription)")
            }
        }
        return files
    }
}
