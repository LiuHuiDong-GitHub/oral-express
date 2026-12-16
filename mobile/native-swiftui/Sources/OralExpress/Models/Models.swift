//  Models.swift
//  数据模型与现有 src/app.js 的 state 结构 1:1 对齐：
//   - 字段名一字不差（云端 Supabase 里就是这份 JSON）
//   - id 键的字典必须编码成 JSON 对象（{"12": {...}}），不能是 Swift 默认的数组，
//     否则和网页端互相同步会直接错乱。

import Foundation

// MARK: - 题库

struct Sentence: Codable, Identifiable, Hashable {
    var id: Int
    var zh: String
    var en: String
    var alts: [String]
    var len: String?
    var grammar: String?

    /// 展示/导出用中文：去掉句尾的「。」（英文句点保留）
    var zhText: String {
        var out = zh
        while out.hasSuffix("。") {
            out.removeLast()
        }
        return out
    }
}

struct SentencePack: Codable {
    var version: Int?
    var total: Int?
    var sentences: [Sentence]
}

/// 本地暂存的云同步状态：哪些用户有未提交的进度、上次提交结果
struct CloudSyncState: Codable {
    /// 有本地变更、尚未成功提交到云端的用户 id
    var dirtyUserIds: [String] = []
    /// 题库改版后需要把「已清空的进度」强制覆盖到云端，此期间绝不拉取旧进度
    var pendingReset: Bool = false
    /// 上次同步动作："push"（退出提交）/ "pull"（启动拉取）
    var lastAction: String?
    /// 上次同步结果："ok" / "failed"
    var lastResult: String?
    /// 上次同步时间（ISO8601）
    var lastAt: String?
    /// 每个用户上次同步到的云端 updated_at，用于跳过无变化的拉取
    var userStamps: [String: String] = [:]

    /// 顶部提示词：以本地是否仍有未提交数据为准
    var hintText: String {
        dirtyUserIds.isEmpty ? "已云同步" : "未云同步"
    }
}

// MARK: - Int 键的字典（编码为 JSON 对象）

/// 以 Int 为键的字典，JSON 表示成对象而不是数组。
struct IntKeyed<Value: Codable & Hashable>: Codable, Hashable, Sequence {
    private(set) var storage: [Int: Value]

    init(_ storage: [Int: Value] = [:]) {
        self.storage = storage
    }

    init(dictionary: [Int: Value]) {
        self.storage = dictionary
    }

    subscript(key: Int) -> Value? {
        get { storage[key] }
        set { storage[key] = newValue }
    }

    var keys: Dictionary<Int, Value>.Keys { storage.keys }
    var count: Int { storage.count }
    var isEmpty: Bool { storage.isEmpty }
    var dictionary: [Int: Value] { storage }

    func makeIterator() -> Dictionary<Int, Value>.Iterator { storage.makeIterator() }

    mutating func removeValue(forKey key: Int) {
        storage.removeValue(forKey: key)
    }

    mutating func removeAll() {
        storage.removeAll()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        var mapped: [String: Value] = [:]
        mapped.reserveCapacity(storage.count)
        for (key, value) in storage { mapped[String(key)] = value }
        try container.encode(mapped)
    }

    func mapValues<T: Codable & Hashable>(_ transform: (Value) throws -> T) rethrows -> IntKeyed<T> {
        let mapped = try Dictionary(uniqueKeysWithValues: storage.map { ($0.key, try transform($0.value)) })
        return IntKeyed<T>(mapped)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // 正常情况：JSON 对象
        if let mapped = try? container.decode([String: Value].self) {
            var result: [Int: Value] = [:]
            result.reserveCapacity(mapped.count)
            for (key, value) in mapped {
                if let id = Int(key) { result[id] = value }
            }
            storage = result
            return
        }
        // 容错：万一读到 Swift 默认的 [[key, value]] 数组格式
        if let pairs = try? container.decode([Pair].self) {
            var result: [Int: Value] = [:]
            for pair in pairs { result[pair.key] = pair.value }
            storage = result
            return
        }
        storage = [:]
    }

    private struct Pair: Codable {
        let key: Int
        let value: Value

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            key = try container.decode(Int.self)
            value = try container.decode(Value.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(key)
            try container.encode(value)
        }
    }
}

extension IntKeyed: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (Int, Value)...) {
        var result: [Int: Value] = [:]
        for (key, value) in elements { result[key] = value }
        storage = result
    }
}

// MARK: - 练习记录

struct Completion: Codable, Hashable {
    var at: Double
    var spoken: String

    init(at: Double, spoken: String) {
        self.at = at
        self.spoken = spoken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = (try? c.decode(Double.self, forKey: .at)) ?? 0
        spoken = (try? c.decode(String.self, forKey: .spoken)) ?? ""
    }

    private enum CodingKeys: String, CodingKey { case at, spoken }
}

/// 错句记录，字段与 app.js 的 rec 一一对应。
struct ErrorRecord: Codable, Hashable {
    var repeatsLeft: Int
    var doneCount: Int
    var initialPassed: Bool
    var errorAt: Double
    var errorDate: String
    var firstDoneDate: String
    var dueSession: Int
    var lastSpoken: String
    var markedText: String
    var at: Double
    var mode: String?

    init(repeatsLeft: Int = 1,
         doneCount: Int = 0,
         initialPassed: Bool = false,
         errorAt: Double = 0,
         errorDate: String = "",
         firstDoneDate: String = "",
         dueSession: Int = 0,
         lastSpoken: String = "",
         markedText: String = "",
         at: Double = 0,
         mode: String? = nil) {
        self.repeatsLeft = repeatsLeft
        self.doneCount = doneCount
        self.initialPassed = initialPassed
        self.errorAt = errorAt
        self.errorDate = errorDate
        self.firstDoneDate = firstDoneDate
        self.dueSession = dueSession
        self.lastSpoken = lastSpoken
        self.markedText = markedText
        self.at = at
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey {
        case repeatsLeft = "repeat"
        case doneCount = "done"
        case initialPassed, errorAt, errorDate
        case firstDoneDate, dueSession, lastSpoken, markedText, at, mode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 旧版 WebView 用 repeat / done；新版数据两者都可能出现，全部容错。
        repeatsLeft = (try? c.decode(Int.self, forKey: .repeatsLeft)) ?? 1
        doneCount = (try? c.decode(Int.self, forKey: .doneCount)) ?? 0
        initialPassed = (try? c.decode(Bool.self, forKey: .initialPassed)) ?? false
        errorAt = (try? c.decode(Double.self, forKey: .errorAt)) ?? 0
        errorDate = (try? c.decode(String.self, forKey: .errorDate)) ?? ""
        firstDoneDate = (try? c.decode(String.self, forKey: .firstDoneDate)) ?? ""
        dueSession = (try? c.decode(Int.self, forKey: .dueSession)) ?? 0
        lastSpoken = (try? c.decode(String.self, forKey: .lastSpoken)) ?? ""
        markedText = (try? c.decode(String.self, forKey: .markedText)) ?? ""
        at = (try? c.decode(Double.self, forKey: .at)) ?? 0
        mode = try? c.decode(String.self, forKey: .mode)
        // 老数据没有 errorAt：退回 at，再退回 errorDate 当天 0 点。
        if errorAt <= 0 { errorAt = at > 0 ? at : DateHelper.millis(fromDayString: errorDate) }
        if errorDate.isEmpty { errorDate = DateHelper.todayString() }
    }
}

/// 听力「最近一次错误」记录（app.js 里是 { spoken, mode, at }）。
struct ListenLastError: Codable, Hashable {
    var spoken: String
    var mode: String
    var at: Double

    private enum CodingKeys: String, CodingKey { case spoken, mode, at }

    init(spoken: String, mode: String, at: Double) {
        self.spoken = spoken
        self.mode = mode
        self.at = at
    }

    init(from decoder: Decoder) throws {
        // 兼容老数据：可能直接是一段字符串
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            spoken = text
            mode = Evaluator.isLikelyChineseText(text) ? "zh" : "en"
            at = 0
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spoken = (try? c.decode(String.self, forKey: .spoken)) ?? ""
        mode = (try? c.decode(String.self, forKey: .mode)) ?? "en"
        at = (try? c.decode(Double.self, forKey: .at)) ?? 0
    }
}

// MARK: - 用户

struct User: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var createdAt: Double

    // 口语
    var completed: IntKeyed<Completion>
    var corrected: IntKeyed<Completion>
    var errors: IntKeyed<ErrorRecord>
    var lastErrors: IntKeyed<String>
    var tomorrowReview: [Int]
    var lifetimeErrors: Int
    var lastSessionDate: String
    var dailyReview: [Int]
    var finalReviewDone: IntKeyed<Bool>
    var finalReviewActive: Bool
    var sessionSeq: Int
    var lastBuiltSession: Int
    var phase: String

    // 听力
    var listenCompleted: IntKeyed<Completion>
    var listenCorrected: IntKeyed<Completion>
    var listenErrors: IntKeyed<ErrorRecord>
    var listenLastErrors: IntKeyed<ListenLastError>
    var listenTomorrowReview: [Int]
    var listenDailyReview: [Int]
    var listenFinalReviewDone: IntKeyed<Bool>
    var listenFinalReviewActive: Bool
    var listenLifetimeErrors: Int
    var listenLastSessionDate: String
    var listenSessionSeq: Int
    var listenLastBuiltSession: Int
    var listenRetellEn: Bool
    var listenCoverHintDate: String

    static func makeID() -> String {
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(5)).lowercased()
        return "u_\(stamp)_\(suffix)"
    }

    static func empty(name: String) -> User {
        User(id: makeID(),
             name: name.trimmingCharacters(in: .whitespacesAndNewlines),
             createdAt: DateHelper.nowMillis(),
             completed: IntKeyed(),
             corrected: IntKeyed(),
             errors: IntKeyed(),
             lastErrors: IntKeyed(),
             tomorrowReview: [],
             lifetimeErrors: 0,
             lastSessionDate: DateHelper.todayString(),
             dailyReview: [],
             finalReviewDone: IntKeyed(),
             finalReviewActive: false,
             sessionSeq: 0,
             lastBuiltSession: 0,
             phase: "oral",
             listenCompleted: IntKeyed(),
             listenCorrected: IntKeyed(),
             listenErrors: IntKeyed(),
             listenLastErrors: IntKeyed(),
             listenTomorrowReview: [],
             listenDailyReview: [],
             listenFinalReviewDone: IntKeyed(),
             listenFinalReviewActive: false,
             listenLifetimeErrors: 0,
             listenLastSessionDate: DateHelper.todayString(),
             listenSessionSeq: 0,
             listenLastBuiltSession: 0,
             listenRetellEn: true,
             listenCoverHintDate: "")
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, createdAt
        case completed, corrected, errors, lastErrors, tomorrowReview, lifetimeErrors
        case lastSessionDate, dailyReview, finalReviewDone, finalReviewActive
        case sessionSeq, lastBuiltSession, phase
        case listenCompleted, listenCorrected, listenErrors, listenLastErrors
        case listenTomorrowReview, listenDailyReview
        case listenFinalReviewDone, listenFinalReviewActive
        case listenLifetimeErrors, listenLastSessionDate, listenSessionSeq
        case listenLastBuiltSession, listenRetellEn, listenCoverHintDate
        // 云同步元字段
        case updatedAt = "__updatedAt"
        case syncVersion = "__syncVersion"
    }

    /// 云端往返的元数据（不参与业务，原样带回服务端）。
    var updatedAt: String = ""
    var syncVersion: Int = 0

    init(id: String, name: String, createdAt: Double,
         completed: IntKeyed<Completion>, corrected: IntKeyed<Completion>,
         errors: IntKeyed<ErrorRecord>, lastErrors: IntKeyed<String>,
         tomorrowReview: [Int], lifetimeErrors: Int, lastSessionDate: String,
         dailyReview: [Int], finalReviewDone: IntKeyed<Bool>, finalReviewActive: Bool,
         sessionSeq: Int, lastBuiltSession: Int, phase: String,
         listenCompleted: IntKeyed<Completion>, listenCorrected: IntKeyed<Completion>,
         listenErrors: IntKeyed<ErrorRecord>, listenLastErrors: IntKeyed<ListenLastError>,
         listenTomorrowReview: [Int], listenDailyReview: [Int],
         listenFinalReviewDone: IntKeyed<Bool>, listenFinalReviewActive: Bool,
         listenLifetimeErrors: Int, listenLastSessionDate: String,
         listenSessionSeq: Int, listenLastBuiltSession: Int,
         listenRetellEn: Bool, listenCoverHintDate: String) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.completed = completed
        self.corrected = corrected
        self.errors = errors
        self.lastErrors = lastErrors
        self.tomorrowReview = tomorrowReview
        self.lifetimeErrors = lifetimeErrors
        self.lastSessionDate = lastSessionDate
        self.dailyReview = dailyReview
        self.finalReviewDone = finalReviewDone
        self.finalReviewActive = finalReviewActive
        self.sessionSeq = sessionSeq
        self.lastBuiltSession = lastBuiltSession
        self.phase = phase
        self.listenCompleted = listenCompleted
        self.listenCorrected = listenCorrected
        self.listenErrors = listenErrors
        self.listenLastErrors = listenLastErrors
        self.listenTomorrowReview = listenTomorrowReview
        self.listenDailyReview = listenDailyReview
        self.listenFinalReviewDone = listenFinalReviewDone
        self.listenFinalReviewActive = listenFinalReviewActive
        self.listenLifetimeErrors = listenLifetimeErrors
        self.listenLastSessionDate = listenLastSessionDate
        self.listenSessionSeq = listenSessionSeq
        self.listenLastBuiltSession = listenLastBuiltSession
        self.listenRetellEn = listenRetellEn
        self.listenCoverHintDate = listenCoverHintDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? User.makeID()
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        createdAt = (try? c.decode(Double.self, forKey: .createdAt)) ?? 0
        completed = (try? c.decode(IntKeyed<Completion>.self, forKey: .completed)) ?? IntKeyed()
        corrected = (try? c.decode(IntKeyed<Completion>.self, forKey: .corrected)) ?? IntKeyed()
        errors = (try? c.decode(IntKeyed<ErrorRecord>.self, forKey: .errors)) ?? IntKeyed()
        lastErrors = (try? c.decode(IntKeyed<String>.self, forKey: .lastErrors)) ?? IntKeyed()
        tomorrowReview = (try? c.decode([Int].self, forKey: .tomorrowReview)) ?? []
        lifetimeErrors = (try? c.decode(Int.self, forKey: .lifetimeErrors)) ?? 0
        lastSessionDate = (try? c.decode(String.self, forKey: .lastSessionDate)) ?? DateHelper.todayString()
        dailyReview = (try? c.decode([Int].self, forKey: .dailyReview)) ?? []
        finalReviewDone = (try? c.decode(IntKeyed<Bool>.self, forKey: .finalReviewDone)) ?? IntKeyed()
        finalReviewActive = (try? c.decode(Bool.self, forKey: .finalReviewActive)) ?? false
        sessionSeq = (try? c.decode(Int.self, forKey: .sessionSeq)) ?? 0
        lastBuiltSession = (try? c.decode(Int.self, forKey: .lastBuiltSession)) ?? 0
        phase = (try? c.decode(String.self, forKey: .phase)) ?? "oral"
        listenCompleted = (try? c.decode(IntKeyed<Completion>.self, forKey: .listenCompleted)) ?? IntKeyed()
        listenCorrected = (try? c.decode(IntKeyed<Completion>.self, forKey: .listenCorrected)) ?? IntKeyed()
        listenErrors = (try? c.decode(IntKeyed<ErrorRecord>.self, forKey: .listenErrors)) ?? IntKeyed()
        listenLastErrors = (try? c.decode(IntKeyed<ListenLastError>.self, forKey: .listenLastErrors)) ?? IntKeyed()
        listenTomorrowReview = (try? c.decode([Int].self, forKey: .listenTomorrowReview)) ?? []
        listenDailyReview = (try? c.decode([Int].self, forKey: .listenDailyReview)) ?? []
        listenFinalReviewDone = (try? c.decode(IntKeyed<Bool>.self, forKey: .listenFinalReviewDone)) ?? IntKeyed()
        listenFinalReviewActive = (try? c.decode(Bool.self, forKey: .listenFinalReviewActive)) ?? false
        listenLifetimeErrors = (try? c.decode(Int.self, forKey: .listenLifetimeErrors)) ?? 0
        listenLastSessionDate = (try? c.decode(String.self, forKey: .listenLastSessionDate)) ?? DateHelper.todayString()
        listenSessionSeq = (try? c.decode(Int.self, forKey: .listenSessionSeq)) ?? 0
        listenLastBuiltSession = (try? c.decode(Int.self, forKey: .listenLastBuiltSession)) ?? 0
        listenRetellEn = (try? c.decode(Bool.self, forKey: .listenRetellEn)) ?? true
        listenCoverHintDate = (try? c.decode(String.self, forKey: .listenCoverHintDate)) ?? ""
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        syncVersion = (try? c.decode(Int.self, forKey: .syncVersion)) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(completed, forKey: .completed)
        try c.encode(corrected, forKey: .corrected)
        try c.encode(errors, forKey: .errors)
        try c.encode(lastErrors, forKey: .lastErrors)
        try c.encode(tomorrowReview, forKey: .tomorrowReview)
        try c.encode(lifetimeErrors, forKey: .lifetimeErrors)
        try c.encode(lastSessionDate, forKey: .lastSessionDate)
        try c.encode(dailyReview, forKey: .dailyReview)
        try c.encode(finalReviewDone, forKey: .finalReviewDone)
        try c.encode(finalReviewActive, forKey: .finalReviewActive)
        try c.encode(sessionSeq, forKey: .sessionSeq)
        try c.encode(lastBuiltSession, forKey: .lastBuiltSession)
        try c.encode(phase, forKey: .phase)
        try c.encode(listenCompleted, forKey: .listenCompleted)
        try c.encode(listenCorrected, forKey: .listenCorrected)
        try c.encode(listenErrors, forKey: .listenErrors)
        try c.encode(listenLastErrors, forKey: .listenLastErrors)
        try c.encode(listenTomorrowReview, forKey: .listenTomorrowReview)
        try c.encode(listenDailyReview, forKey: .listenDailyReview)
        try c.encode(listenFinalReviewDone, forKey: .listenFinalReviewDone)
        try c.encode(listenFinalReviewActive, forKey: .listenFinalReviewActive)
        try c.encode(listenLifetimeErrors, forKey: .listenLifetimeErrors)
        try c.encode(listenLastSessionDate, forKey: .listenLastSessionDate)
        try c.encode(listenSessionSeq, forKey: .listenSessionSeq)
        try c.encode(listenLastBuiltSession, forKey: .listenLastBuiltSession)
        try c.encode(listenRetellEn, forKey: .listenRetellEn)
        try c.encode(listenCoverHintDate, forKey: .listenCoverHintDate)
        if !updatedAt.isEmpty { try c.encode(updatedAt, forKey: .updatedAt) }
        if syncVersion > 0 { try c.encode(syncVersion, forKey: .syncVersion) }
    }

    /// 兼容老数据：补齐缺失字段与类型（对应 app.js 的 normalizeUser）。
    func normalized() -> User {
        var u = self
        u.tomorrowReview = u.tomorrowReview.filter { $0 > 0 }
        u.dailyReview = u.dailyReview.filter { $0 > 0 }
        u.listenTomorrowReview = u.listenTomorrowReview.filter { $0 > 0 }
        u.listenDailyReview = u.listenDailyReview.filter { $0 > 0 }
        if u.lastSessionDate.isEmpty { u.lastSessionDate = DateHelper.todayString() }
        if u.listenLastSessionDate.isEmpty { u.listenLastSessionDate = DateHelper.todayString() }
        return u
    }
}

// MARK: - 全局状态

struct AppState: Codable {
    var currentUserId: String?
    var users: [User]
    /// 题库版本：题库重编后旧进度（id 已错位）必须作废
    var packVersion: Int

    /// 当前题库版本（口语 15000 / 听力 10000 的阶梯题库）
    static let currentPackVersion = 2

    static let empty = AppState(currentUserId: nil, users: [], packVersion: currentPackVersion)

    init(currentUserId: String?, users: [User], packVersion: Int = AppState.currentPackVersion) {
        self.currentUserId = currentUserId
        self.users = users
        self.packVersion = packVersion
    }

    private enum CodingKeys: String, CodingKey { case currentUserId, users, packVersion }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentUserId = try? c.decode(String.self, forKey: .currentUserId)
        users = (try? c.decode([User].self, forKey: .users)) ?? []
        packVersion = (try? c.decode(Int.self, forKey: .packVersion)) ?? 1
    }
}

// MARK: - 阶段与判定结果

enum Phase: String {
    case oral
    case listening
}

/// 本地评测结果（对应 evaluate.js 的返回值）。
struct EvaluateResult {
    var empty: Bool = false
    var chinese: Bool = false
    var english: Bool = false
    var correct: Bool = false
    var score: Double = 0
    var contentChars: Int = 0
    /// 判题后最终采用的复述文本（云端 heard 可能覆盖原始识别结果）。
    var spoken: String = ""
    var markedHTML: String = ""
    var markedText: String = ""
    var correction: String = ""
    var alts: [String] = []
    var errorCount: Int = 0
    var comment: String = ""
}
