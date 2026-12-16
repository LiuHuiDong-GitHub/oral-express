//  CloudService.swift
//  Supabase 手动云同步（仅用户点击「云同步已开启」时触发，不做自动同步）。
//
//  与原版 src/cloud.js 的 pull / push / mergeUser / log / flushLogs 行为等价：
//   - progress 表：按 user_name 同步单用户进度（state = 整个用户对象 JSON）
//   - logs 表：异常 / 麦克风失败 / 运行时错误
//   - 合并策略：集合并集；逐条错句取 at 较新者；will-cancel 僵尸错句（任一端已 completed）
//   - 阶段按 __updatedAt 较新者；会话序号取最大；__syncVersion 乐观锁。

import Foundation
#if canImport(UIKit)
import UIKit
#endif

final class CloudService {

    static let shared = CloudService()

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

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
    func push(user: User) async -> Bool {
        guard let url = tableURL else { return false }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "on_conflict", value: "user_name")]
        guard let finalURL = components?.url else { return false }
        var encoded = user
        encoded.updatedAt = Self.timestamp()
        guard let encodedData = try? JSONEncoder().encode(encoded),
              let stateObject = try? JSONSerialization.jsonObject(with: encodedData) else { return false }
        let body: [[String: Any]] = [["user_name": user.name, "state": stateObject, "updated_at": encoded.updatedAt]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return false }

        var request = URLRequest(url: finalURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.httpBody = bodyData
        headers(extra: ["Prefer": "resolution=merge-duplicates,return=minimal"])
            .forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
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

        // 阶段：取 __updatedAt 较新者
        let localNewer = local.updatedAt >= remote.updatedAt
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
        let (_, response) = try await URLSession.shared.data(for: request)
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
