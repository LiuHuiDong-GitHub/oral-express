//  Storage.swift
//  本地状态持久化（对应网页端 api.saveState / api.loadState）。
//  状态写入 Documents 目录的 state.json；题库从 App Bundle 读取。

import Foundation

final class AppStorage {

    static let shared = AppStorage()

    let documentsURL: URL

    private let fileManager = FileManager.default

    private init() {
        self.documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var stateURL: URL {
        documentsURL.appendingPathComponent("state.json")
    }

    func loadState() -> AppState {
        guard let data = try? Data(contentsOf: stateURL) else { return .empty }
        guard let state = try? JSONDecoder().decode(AppState.self, from: data) else { return .empty }
        var normalized = state
        normalized.users = state.users.map { $0.normalized() }
        return normalized
    }

    func saveState(_ state: AppState) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = []
            let data = try encoder.encode(state)
            // 原子写入，避免中途被杀导致状态文件损坏。
            try data.write(to: stateURL, options: .atomic)
        } catch {
            #if DEBUG
            print("[AppStorage] saveState failed: \(error)")
            #endif
        }
    }

    // MARK: - 题库

    func loadSentencePack(name: String) -> SentencePack? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SentencePack.self, from: data)
    }
}
