//  CloudService.swift
//  Supabase 手动云同步（仅用户点击「云同步已开启」时触发，不做自动同步）。
//
//  与原版 src/cloud.js 的 pull / push / mergeUser / log / flushLogs 行为等价：
//   - progress 表：按 user_name 同步单用户进度（state = 整个用户对象 JSON）
//   - logs 表：异常 / 麦克风失败 / 运行时错误
//   - 合并策略：集合并集；逐条错句取 at 较新者；will-cancel 僵尸错句（任一端已 completed）
//   - 阶段按 __updatedAt 较新者；会话序号取最大；__syncVersion 乐观锁。

import Foundation
import Compression
#if canImport(UIKit)
import UIKit
#endif

final class CloudService {

    static let shared = CloudService()

    /// 专用会话：短超时、主机并发 6，避免首次 DNS/TLS 握手阻塞 UI。
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    private var tableURL: URL? {
        guard Keys.hasSupabase, let url = URL(string: Keys.supabaseURL) else { return nil }
        return url.appendingPathComponent("rest/v1/progress")
    }

    private func headers(extra: [String: String] = [:]) -> [String: String] {
        var h: [String: String] = [
            "apikey": Keys.supabaseAnonKey,
            "Authorization": "Bearer \(Keys.supabaseAnonKey)",
            "Content-Type": "application/json"
        ]
        extra.forEach { h[$0.key] = $0.value }
        return h
    }

    // MARK: - pull / push

    /// 拉取结果三态：区分「云端确无记录」与「请求失败」，
    /// 避免拉取失败时误把本地空进度推上去覆盖云端旧数据。
    enum PullOutcome {
        case found(User)
        case absent
        case failed
    }

    func pull(name: String) async -> PullOutcome {
        guard let tableURL, var components = URLComponents(url: tableURL, resolvingAgainstBaseURL: false) else {
            return .failed
        }
        components.queryItems = [
            URLQueryItem(name: "user_name", value: "eq.\(name)"),
            URLQueryItem(name: "select", value: "state,updated_at"),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components.url else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        headers().forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return .failed }

        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return .failed
        }
        guard let row = rows.first, let state = row["state"] else { return .absent }
        guard let stateData = try? JSONSerialization.data(withJSONObject: state),
              let user = try? JSONDecoder().decode(User.self, from: stateData) else {
            return .failed
        }
        var u = user.normalized()
        u.updatedAt = row["updated_at"] as? String ?? u.updatedAt
        return .found(u)
    }

    /// 推送当前用户进度（按 user_name upsert）。
    /// 返回推送时的 updated_at（本地生成，可作为下次拉取的比较基准）；nil 表示失败。
    func push(user: User) async -> String? {
        guard let url = tableURL else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "on_conflict", value: "user_name"),
            URLQueryItem(name: "select", value: "updated_at")
        ]
        guard let finalURL = components?.url else { return nil }
        var encoded = user
        let ts = Self.timestamp()
        encoded.updatedAt = ts
        guard let encodedData = try? JSONEncoder().encode(encoded),
              let stateObject = try? JSONSerialization.jsonObject(with: encodedData) else { return nil }
        let body: [[String: Any]] = [["user_name": user.name, "state": stateObject, "updated_at": ts]]
        guard let rawBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: finalURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.httpBody = rawBody
        headers(extra: ["Prefer": "resolution=merge-duplicates,return=representation"])
            .forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        guard (200..<300).contains(http.statusCode) else { return nil }

        // 优先取服务端写入的 updated_at（数据库触发器生成，避免设备时钟漂移）；
        // 若触发器尚未装配，则回退本地生成的时间戳。
        if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let updatedAt = arr.first?["updated_at"] as? String, !updatedAt.isEmpty {
            return updatedAt
        }
        return ts
    }

    // MARK: - 批量同步（减少往返 + 跳过未变化用户）

    /// 只取各用户的 updated_at（极小响应），用于判断是否需要拉取 state。
    /// 返回 nil 表示请求失败。
    func pullStamps(names: [String]) async -> [String: String]? {
        guard let tableURL, var components = URLComponents(url: tableURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard let list = Self.inList(names) else { return [:] }
        components.queryItems = [
            URLQueryItem(name: "select", value: "user_name,updated_at"),
            URLQueryItem(name: "user_name", value: "in.(\(list))")
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        headers().forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        var stamps: [String: String] = [:]
        for row in rows {
            guard let name = row["user_name"] as? String else { continue }
            stamps[name] = row["updated_at"] as? String ?? ""
        }
        return stamps
    }

    /// 批量拉取结果：ok=false 表示请求失败（不能用「空结果」判断云端无数据）
    struct PullStatesResult {
        var users: [String: User] = [:]
        var ok: Bool = false
    }

    /// 一次请求拉取多个用户的完整 state（仅对 stamps 变化的用户调用）。
    func pullStates(names: [String]) async -> PullStatesResult {
        guard let tableURL, var components = URLComponents(url: tableURL, resolvingAgainstBaseURL: false) else {
            return PullStatesResult()
        }
        guard let list = Self.inList(names) else { return PullStatesResult(users: [:], ok: true) }
        components.queryItems = [
            URLQueryItem(name: "select", value: "user_name,state,updated_at"),
            URLQueryItem(name: "user_name", value: "in.(\(list))")
        ]
        guard let url = components.url else { return PullStatesResult() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        headers().forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return PullStatesResult() }
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return PullStatesResult()
        }
        var result: PullStatesResult = PullStatesResult(users: [:], ok: true)
        for row in rows {
            guard let name = row["user_name"] as? String,
                  let state = row["state"],
                  let stateData = try? JSONSerialization.data(withJSONObject: state),
                  var user = try? JSONDecoder().decode(User.self, from: stateData) else { continue }
            user = user.normalized()
            user.updatedAt = row["updated_at"] as? String ?? user.updatedAt
            result.users[name] = user
        }
        return result
    }

    // MARK: - 时间比较（云端返回 +00:00，本地写 Z，必须按 Date 比而不是字符串）

    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func timestampDate(_ text: String) -> Date? {
        if text.isEmpty { return nil }
        if let d = isoWithFraction.date(from: text) { return d }
        if let d = isoPlain.date(from: text) { return d }
        return nil
    }

    /// a 是否不早于 b（解析失败时退回字符串比较）
    static func isAtLeastAsNew(_ a: String, _ b: String) -> Bool {
        if let da = timestampDate(a), let db = timestampDate(b) { return da >= db }
        return a >= b
    }

    /// PostgREST 的 in.(...) 列表，需要给含逗号/括号/引号的用户名加双引号
    private static func inList(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return names.map { name -> String in
            if name.contains(where: { ",()\" ".contains($0) }) {
                return "\"" + name.replacingOccurrences(of: "\"", with: "\\\"") + "\""
            }
            return name
        }.joined(separator: ",")
    }

    // MARK: - 合并（等价原版 cloud.js mergeUser）

    /// 把远端进度合并到本地，返回合并后的用户（不修改 state，调用方负责 replaceUser + persist）。
    func merge(local: User, remote: User) -> User {
        guard let remote = normalize(remote) else { return local }
        var merged = local

        // 集合并集（口语 / 听力各自）
        for (id, completion) in remote.completed.storage where merged.completed[id] == nil {
            merged.completed[id] = completion
        }
        for (id, completion) in remote.corrected.storage where merged.corrected[id] == nil {
            merged.corrected[id] = completion
        }
        for (id, rec) in remote.errors.storage {
            if let existing = merged.errors[id] {
                if rec.at > existing.at {
                    merged.errors[id] = rec
                }
            } else {
                merged.errors[id] = rec
            }
        }
        for (id, text) in remote.lastErrors.storage where merged.lastErrors[id] == nil {
            merged.lastErrors[id] = text
        }
        for (id, completion) in remote.listenCompleted.storage where merged.listenCompleted[id] == nil {
            merged.listenCompleted[id] = completion
        }
        for (id, completion) in remote.listenCorrected.storage where merged.listenCorrected[id] == nil {
            merged.listenCorrected[id] = completion
        }
        for (id, rec) in remote.listenErrors.storage {
            if let existing = merged.listenErrors[id] {
                if rec.at > existing.at {
                    merged.listenErrors[id] = rec
                }
            } else {
                merged.listenErrors[id] = rec
            }
        }
        for (id, rec) in remote.listenLastErrors.storage where merged.listenLastErrors[id] == nil {
            merged.listenLastErrors[id] = rec
        }

        // 计数器取最大
        merged.lifetimeErrors = max(local.lifetimeErrors, remote.lifetimeErrors)
        merged.listenLifetimeErrors = max(local.listenLifetimeErrors, remote.listenLifetimeErrors)
        merged.sessionSeq = max(local.sessionSeq, remote.sessionSeq)
        merged.listenSessionSeq = max(local.listenSessionSeq, remote.listenSessionSeq)

        // 阶段：取 updatedAt 较新者（按 Date 比较，云端 +00:00 与本机 Z 格式不同）
        let localNewer = Self.isAtLeastAsNew(local.updatedAt, remote.updatedAt)
        merged.phase = localNewer ? local.phase : remote.phase
        merged.listenRetellEn = localNewer ? local.listenRetellEn : remote.listenRetellEn

        // 僵尸错句清理：任一端已 completed，就从 errors / listenErrors 剔除
        let doneKey = merged.completed.storage
        for id in merged.errors.storage.keys where doneKey[id] != nil {
            merged.errors.removeValue(forKey: id)
        }
        let listenDoneKey = merged.listenCompleted.storage
        for id in merged.listenErrors.storage.keys where listenDoneKey[id] != nil {
            merged.listenErrors.removeValue(forKey: id)
        }

        // 队列里引用无效 id 剔除（避免 nextSentence 因无效首项直接判"暂无"）
        merged.dailyReview = merged.dailyReview.filter { merged.errors[$0] != nil }
        merged.listenDailyReview = merged.listenDailyReview.filter { merged.listenErrors[$0] != nil }

        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        merged.syncVersion = max(local.syncVersion, remote.syncVersion)
        return merged
    }

    private func normalize(_ user: User) -> User? {
        // 原版 mergeUser 对 remote 为空只做 defensive 判断，这里保留用户本体。
        user
    }

    // MARK: - 日志（离线队列补传）

    private let logQueueMax = 200

    private var queueURL: URL {
        AppStorage.shared.documentsURL.appendingPathComponent("oral_log_queue.json")
    }

    private func readQueue() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: queueURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr
    }

    private func writeQueue(_ arr: [[String: Any]]) {
        let limited = Array(arr.suffix(logQueueMax))
        if let data = try? JSONSerialization.data(withJSONObject: limited) {
            try? data.write(to: queueURL, options: .atomic)
        }
    }

    /// 写一条日志：离线或发送失败进本地队列，联网后 `flushLogs()` 补传。
    func log(userName: String, level: String, message: String, detail: [String: Any]? = nil) {
        guard Keys.hasSupabase else { return }
        var body: [String: Any] = [
            "user_name": userName,
            "platform": "ios",
            "device": Self.deviceName,
            "level": level,
            "message": String(message.prefix(2000))
        ]
        if let detail { body["detail"] = detail }
        guard NetworkMonitor.shared.isOnline else {
            writeQueue(readQueue() + [body])
            return
        }
        Task {
            do {
                try await postLogs([body])
            } catch {
                writeQueue(readQueue() + [body])
            }
        }
    }

    /// 补传离线日志（联网恢复 / 手动同步后调用）。
    func flushLogs() {
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline else { return }
        let queue = readQueue()
        guard !queue.isEmpty else { return }
        writeQueue([])
        Task {
            do {
                try await postLogs(queue)
            } catch {
                writeQueue(readQueue() + queue)
            }
        }
    }

    private func postLogs(_ rows: [[String: Any]]) async throws {
        guard let url = URL(string: Keys.supabaseURL + "/rest/v1/logs") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        headers(extra: ["Prefer": "return=minimal"]).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: rows)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    static var deviceName: String {
#if canImport(UIKit)
        return UIDevice.current.model
#else
        return "unknown"
#endif
    }

    static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
}
