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

    // MARK: - 云同步暂存（脏标记 + 上次提交结果）

    private var cloudSyncURL: URL {
        documentsURL.appendingPathComponent("cloud-sync.json")
    }

    func loadCloudSync() -> CloudSyncState {
        guard let data = try? Data(contentsOf: cloudSyncURL),
              let s = try? JSONDecoder().decode(CloudSyncState.self, from: data) else {
            return CloudSyncState()
        }
        return s
    }

    func saveCloudSync(_ s: CloudSyncState) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: cloudSyncURL, options: .atomic)
    }

    // MARK: - 题库

    /// 慢路径：解析 Bundle 内的题库文件（MessagePack 为主，兼容旧的 JSON）。
    /// 仅在缓存缺失时使用，应在后台线程调用。
    /// 只取题库原始字节（内存映射，几乎不占常驻内存），配合 MsgPack.buildSentenceIndex 做按需加载。
    func loadSentencePackData(name: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "msgpack") else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    func loadSentencePack(name: String) -> SentencePack? {
        if let url = Bundle.main.url(forResource: name, withExtension: "msgpack"),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           let pack = MsgPack.decodeSentencePack(data) {
            return pack
        }
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SentencePack.self, from: data)
    }

    /// 快路径：命中二进制缓存时直接解码（比解析 JSON 快数倍），未命中则解析后回写缓存。
    /// 缓存按 App 构建版本失效，Bundle 升级后自动重建。
    func loadSentencePackFast(name: String) -> SentencePack? {
        let build = Self.bundleBuild
        let cacheURL = sentenceCacheURL(name: name, build: build)

        if let data = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
           let cached = try? PropertyListDecoder().decode(CachedPack.self, from: data),
           cached.build == build {
            BootTrace.mark("题库二进制缓存命中（\(name)）")
            return SentencePack(version: cached.version, total: cached.total, sentences: cached.sentences)
        }

        BootTrace.mark("题库缓存未命中，开始解析 JSON（\(name)）")
        guard let pack = loadSentencePack(name: name) else { return nil }
        let cached = CachedPack(build: build,
                               version: pack.version,
                               total: pack.total,
                               sentences: pack.sentences)
        if let encoded = try? PropertyListEncoder().encode(cached) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }
        BootTrace.mark("JSON 解析完成并写入二进制缓存（\(name)）")
        return pack
    }

    private func sentenceCacheURL(name: String, build: String) -> URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("pack-\(name)-\(build).bin")
    }

    private static var bundleBuild: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(version).\(build)"
    }

    private struct CachedPack: Codable {
        var build: String
        var version: Int?
        var total: Int?
        var sentences: [Sentence]
    }
}
