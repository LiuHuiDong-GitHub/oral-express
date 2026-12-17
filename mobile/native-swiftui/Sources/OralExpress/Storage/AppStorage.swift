//  Storage.swift
//  本地状态持久化（对应网页端 api.saveState / api.loadState）。
//  状态写入 Documents 目录的 state.json；题库从 App Bundle 读取。

import Foundation

final class AppStorage {

    static let shared = AppStorage()

    let documentsURL: URL

    private let fileManager = FileManager.default
    /// state.json / cloud-sync.json 的写入在串列后台队列执行，避免在主线程阻塞 UI（state 约 900KB，每次作答都会持久化）。
    private let writeQueue = DispatchQueue(label: "oralexpress.state-write", qos: .utility)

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

    /// 持久化 state（异步：主线程立即返回，写入在后台串列队列按调用顺序执行）。
    func saveState(_ state: AppState) {
        writeQueue.async { [weak self] in
            self?.writeState(state)
        }
    }

    /// 等待所有已提交的写入执行完毕（退场、杀进程前调用，保证最后一次进度落盘）。
    func flushState() {
        writeQueue.sync {}
    }

    private func writeState(_ state: AppState) {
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

    /// 中文原句长度分布缓存（94% 分位阈值），按题库版本失效
    struct ZhLengthStats: Codable {
        var packVersion: Int
        /// ≤ 该字符数算普通长句（最多 2 行）；> 该值为超长句（最多 3 行）
        var twoLineLimit: Int
    }

    private var zhStatsURL: URL {
        documentsURL.appendingPathComponent("zh-length-stats.json")
    }

    func loadZhLengthStats(packVersion: Int) -> ZhLengthStats? {
        guard let data = try? Data(contentsOf: zhStatsURL),
              let stats = try? JSONDecoder().decode(ZhLengthStats.self, from: data),
              stats.packVersion == packVersion,
              stats.twoLineLimit > 0 else { return nil }
        return stats
    }

    func saveZhLengthStats(packVersion: Int, twoLineLimit: Int) {
        let stats = ZhLengthStats(packVersion: packVersion, twoLineLimit: twoLineLimit)
        guard let data = try? JSONEncoder().encode(stats) else { return }
        try? data.write(to: zhStatsURL, options: .atomic)
    }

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
    /// 缓存按「构建版本 + 题库文件指纹」失效：题库重编后即使 App 版本号不变也会重建。
    func loadSentencePackFast(name: String) -> SentencePack? {
        // 缓存 key 必须同时包含「构建号 + 题库文件指纹」：
        // 只按构建号失效时，题库内容换了而版本号没升，旧缓存会继续命中，导致练习时出现旧题目。
        let build = Self.bundleBuild
        let fingerprint = Self.packFingerprint(name: name)
        let cacheURL = sentenceCacheURL(name: name, key: "\(build)-\(fingerprint)")

        if let data = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
           let cached = try? PropertyListDecoder().decode(CachedPack.self, from: data),
           cached.build == build {
            BootTrace.mark("题库二进制缓存命中（\(name)，\(fingerprint)）")
            return SentencePack(version: cached.version, total: cached.total, sentences: cached.sentences)
        }

        BootTrace.mark("题库缓存未命中，开始解析题库（\(name)）")
        guard let pack = loadSentencePack(name: name) else { return nil }
        let cached = CachedPack(build: build,
                               version: pack.version,
                               total: pack.total,
                               sentences: pack.sentences)
        if let encoded = try? PropertyListEncoder().encode(cached) {
            try? encoded.write(to: cacheURL, options: .atomic)
            pruneStaleCache(name: name, keeping: cacheURL)
        }
        BootTrace.mark("msgpack 解析完成并写入二进制缓存（\(name)）")
        return pack
    }

    /// 清理同一题库的历史缓存（旧 key 的文件），避免题库重编后旧缓存永远堆积。
    private func pruneStaleCache(name: String, keeping current: URL) {
        let dir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let prefix = "pack-\(name)-"
        for f in files where f.lastPathComponent.hasPrefix(prefix) && f != current {
            try? fileManager.removeItem(at: f)
        }
    }

    private func sentenceCacheURL(name: String, key: String) -> URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("pack-\(name)-\(key).bin")
    }

    /// 题库文件指纹：文件大小 + 头部 256 字节采样，题库重编后必然变化。
    private static func packFingerprint(name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "msgpack"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int else { return "0" }
        var hash: UInt32 = 2_166_136_261
        if let handle = try? FileHandle(forReadingFrom: url) {
            let head = handle.readData(ofLength: 256)
            try? handle.close()
            for b in head { hash = (hash ^ UInt32(b)) &* 16_777_619 }
        }
        return "\(size)-\(String(hash, radix: 16))"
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
