//  AppModel.swift
//  核心业务状态机。与 src/app.js 的每个函数及其行为 1:1 对齐，包括：
//   - 会话调度（每次进入 sessionSeq +1，finalReviewActive 切换）
//   - 错句复习（24h 跨次第 1 次复习 + 阶段最终复习）
//   - 录音判题（pre-roll 缓冲、按下打断播放、静音判定、峰值增益、候选融合）
//   - 口语/听力 En/中 交替（答对后 3s 自动进下一句）
//   - 手动云同步（启动/操作不再自动同步）

import Foundation
import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class AppModel: ObservableObject {

    /// 全局唯一实例：避免 @StateObject 的 autoclosure 多次求值产生“后台任务跑在废弃实例上”的问题
    static let shared = AppModel()

    // MARK: - 常量

    static let totalOral = 15000
    static let totalListen = 10000

    // MARK: - 持久化

    private let storage = AppStorage.shared
    private var didBoot = false

    @Published private(set) var state: AppState = .empty

    // MARK: - 题库

    @Published private(set) var sentences: [Sentence] = []
    @Published var listenSentences: [Sentence] = []
    /// 听力题库正在后台解析（避免重复拉起加载任务、避免渲染错误空态）
    private var isLoadingListeningPack = false
    /// 题库仍在后台解析中（用于展示加载态而非白屏/空态）
    @Published private(set) var isLoadingSentences = false
    /// 口语中文原句长度分档：≤ 该字符数算普通长句（最多 2 行）；> 该值为超长句（最多 3 行）
    @Published private(set) var oralZhTwoLineLimit: Int = 45
    /// 云端同步先于题库完成并合并了进度，待题库就绪后再渲染首屏
    private var pendingSyncRender = false

    // MARK: - 题库按需加载（滑动窗口）
    /// 题库原始字节（内存映射，不占常驻内存）
    private var sentencePackData: Data?
    /// 句子 id → 字节区间索引（20k 句约 300KB）
    private var sentenceRanges: [Int: Range<Int>] = [:]
    /// 已物化进 sentences 的 id
    private var loadedSentenceIds: Set<Int> = []
    /// 从当前进度往后预取多少句新句
    private let newSentencePrefetch = 120
    /// 内存中句子数量上限（超出后清理不再需要的）
    private let loadedSentenceCap = 600

    // MARK: - 当前练习状态

    @Published private(set) var currentSentence: Sentence?
    @Published private(set) var currentFinalReview = false
    @Published private(set) var currentListenFinalReview = false

    @Published var phase: Phase = .oral
    @Published var listenMode: String = "en"

    // MARK: - 界面反馈

    @Published var hintText: String = ""
    @Published var correctionText: String = ""
    /// 反馈区当前显示的是「练习通过后的英文原句」（需要更大字号 + 黑色）
    @Published var showingPassedOriginal = false
    @Published var altsText: String = ""
    @Published var markedSegments: [MarkedSegment] = []
    @Published var markedTextPlain: String = ""

    // MARK: - 交互状态

    @Published var isRecording = false
    @Published var isThinking = false
    @Published var isPlaying = false
    @Published var awaitingNext = false
    @Published var coversOn = false
    @Published var showMarking = false
    /// 当前口语句子在本轮呈现中说错的次数：第 1 次只留中文提示，第 2 次起揭示英文原句
    @Published private(set) var oralWrongCount = 0

    @Published var showDrawer = false
    @Published var showSetup = false
    @Published var showPhaseModal = false
    @Published var loadingText: String?
    @Published var toast: String?

    /// 顶部云同步状态提示（"已云同步" / "未云同步"）
    /// 顶部云同步状态提示（"已云同步" / "未云同步"），出现后 3 秒自动消失
    @Published private(set) var cloudHintText: String = "已云同步"
    @Published private(set) var cloudHintVisible = false
    private var cloudHintTask: Task<Void, Never>?

    /// 刷新顶部云同步提示并显示 3 秒（云端状态改变、退出提交、手动同步完成时调用）
    private func flashCloudHint() {
        if cloudHintText != cloudSync.hintText {
            cloudHintText = cloudSync.hintText
        }
        cloudHintVisible = true
        cloudHintTask?.cancel()
        cloudHintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.cloudHintVisible = false }
        }
    }
    /// 本地暂存的云同步状态（脏用户列表 + 上次结果）
    private var cloudSync: CloudSyncState = CloudSyncState()

    // 口语说对后自动进入下一句的等待窗口内，禁止新的录音（避免录音与换句冲突）
    @Published private(set) var isWaitingAdvance = false
    // 录音/判题快照（录音期间界面被云端同步刷新也不跑偏；判题用快照句子）
    private var recordSentence: Sentence?

    private var advanceTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // MARK: - 生命周期

    init() {
        BootTrace.mark("AppModel.init 入口")
        cloudSync = storage.loadCloudSync()
        flashCloudHint()
        // 首帧只做毫秒级的本地状态读取；题库解析延后到视图出现后由 startAsyncBoot 触发
        prepareLocalState()
        BootTrace.mark("本地状态就绪（state.json 已读取）")
    }

    /// 视图出现后调用：后台解析题库并完成启动收尾（幂等，可安全重复调用）。
    /// 题库加载与云端同步两者互不依赖，此处并行启动以压缩启动等待。
    func startAsyncBoot() {
        guard !didBoot, sentences.isEmpty, !isLoadingSentences else { return }
        startLoadingSentences()
        // 云端同步与题库解码并行：同步只依赖本地 state.json，不依赖题库，可立即启动。
        Task { await syncOnBoot() }
    }

    /// 题库重编后的版本迁移：旧进度与新题库的句子 id 已完全错位，必须整体作废，
    /// 并把「已清空的进度」强制覆盖到云端（pendingReset），绝不能让旧进度被拉回来。
    private func migratePackVersionIfNeeded() {
        guard state.packVersion < AppState.currentPackVersion else { return }
        for i in state.users.indices {
            var u = state.users[i]
            u.completed = IntKeyed(); u.corrected = IntKeyed(); u.errors = IntKeyed(); u.lastErrors = IntKeyed()
            u.tomorrowReview = []; u.lifetimeErrors = 0; u.lastSessionDate = ""; u.dailyReview = []
            u.finalReviewDone = IntKeyed(); u.finalReviewActive = false
            u.sessionSeq = 0; u.lastBuiltSession = 0; u.phase = "oral"
            u.listenCompleted = IntKeyed(); u.listenCorrected = IntKeyed(); u.listenErrors = IntKeyed()
            u.listenLastErrors = IntKeyed(); u.listenTomorrowReview = []; u.listenDailyReview = []
            u.listenFinalReviewDone = IntKeyed(); u.listenFinalReviewActive = false
            u.listenLifetimeErrors = 0; u.listenLastSessionDate = ""
            u.listenSessionSeq = 0; u.listenLastBuiltSession = 0; u.listenRetellEn = true
            u.listenCoverHintDate = ""
            state.users[i] = u
        }
        state.packVersion = AppState.currentPackVersion
        storage.saveState(state)
        cloudSync.pendingReset = true
        cloudSync.dirtyUserIds = state.users.map { $0.id }
        saveCloudSync()
        BootTrace.mark("题库已重编，旧进度已清零并准备覆盖云端")
    }

    /// 轻量启动：读 state.json（KB 级），立刻让 UI 有内容可渲染。
    private func prepareLocalState() {
        var loaded = storage.loadState()
        loaded.users = loaded.users.map { $0.normalized() }
        // 防御：state.json 里的 currentUserId 指向不存在的用户时，回退到首个用户，避免整屏空白
        if loaded.currentUserId != nil,
           loaded.users.allSatisfy({ $0.id != loaded.currentUserId }) {
            loaded.currentUserId = loaded.users.first?.id
        }
        state = loaded
        migratePackVersionIfNeeded()

        if state.currentUserId == nil, let first = state.users.first {
            state.currentUserId = first.id
        }
        if currentUser == nil {
            showSetup = state.users.isEmpty
        }
    }

    /// 后台解析口语题库（命中二进制缓存时几乎无感），完成后回到主线程收尾。
    private func startLoadingSentences() {
        guard sentences.isEmpty else { return }
        isLoadingSentences = true
        BootTrace.mark("开始加载题库（后台线程）")
        Task.detached(priority: .userInitiated) {
            // 只建字节索引（不物化句子），随后按「今天要练的句子」按需取用
            let data = AppStorage.shared.loadSentencePackData(name: "sentences")
            let ranges = data.flatMap { MsgPack.buildSentenceIndex($0) }
            BootTrace.mark("题库索引构建完成（后台线程）")
            // 中文原句长度分档（94% 分位）：只取 zh 字段，结果缓存在本地，后续启动直接复用
            let twoLineLimit = Self.resolveOralZhTwoLineLimit(data: data, ranges: ranges)
            await MainActor.run {
                if self.oralZhTwoLineLimit != twoLineLimit {
                    self.oralZhTwoLineLimit = twoLineLimit
                }
                if let data, let ranges, !ranges.isEmpty {
                    self.sentencePackData = data
                    self.sentenceRanges = ranges
                    self.isLoadingSentences = false
                    self.ensureSentenceWindow(force: true)
                    BootTrace.mark("题库索引就绪（\(ranges.count) 句），预载 \(self.sentences.count) 句")
                } else if let pack = AppStorage.shared.loadSentencePackFast(name: "sentences") {
                    // 索引失败时回退全量解码，保证功能可用
                    self.sentences = pack.sentences
                    self.loadedSentenceIds = Set(pack.sentences.map(\.id))
                    self.isLoadingSentences = false
                    BootTrace.mark("题库回退全量加载（\(pack.sentences.count) 句）")
                } else {
                    self.isLoadingSentences = false
                }
                self.finishBoot()
            }
        }
    }

    /// 中文原句长度的 94% 分位：≤ 该字符数算普通长句（最多 2 行），> 该值为超长句（最多 3 行）。
    /// 只解码 zh 字段（15000 句约几十毫秒，后台线程），结果按题库版本缓存在本地。
    private static nonisolated func resolveOralZhTwoLineLimit(data: Data?, ranges: [Int: Range<Int>]?) -> Int {
        let packVersion = AppState.currentPackVersion
        if let cached = AppStorage.shared.loadZhLengthStats(packVersion: packVersion) {
            return cached.twoLineLimit
        }
        guard let data, let ranges, !ranges.isEmpty else { return 45 }
        var lengths: [Int] = []
        lengths.reserveCapacity(ranges.count)
        for range in ranges.values {
            guard let zh = MsgPack.decodeZh(data, range: range) else { continue }
            let body = zh.hasSuffix("。") ? zh.dropLast() : zh[...]
            lengths.append(body.count)
        }
        guard !lengths.isEmpty else { return 45 }
        lengths.sort()
        let index = min(lengths.count - 1, Int(Double(lengths.count) * 0.94))
        let limit = lengths[index]
        AppStorage.shared.saveZhLengthStats(packVersion: packVersion, twoLineLimit: limit)
        return limit
    }

    /// 是否属于「前 6% 的超长中文句」（此类句子允许最多 3 行，并收窄左右边距）。
    func isSuperLongOralSentence(_ sentence: Sentence?) -> Bool {
        guard let sentence else { return false }
        return sentence.zhText.count > oralZhTwoLineLimit
    }

    /// 按需物化「当前练习真正要用的句子」：今日复习 / 错句（含最终复习）+ 从首个未完成句起的一段新句。
    /// 调用后 sentences 只包含这些句子，内存占用与题库总量无关。
    func ensureSentenceWindow(force: Bool = false) {
        guard !sentenceRanges.isEmpty, sentencePackData != nil else { return }
        guard let user = currentUser else { return }

        var want = Set<Int>()
        want.formUnion(user.dailyReview)
        want.formUnion(user.tomorrowReview)
        want.formUnion(user.errors.keys)
        want.formUnion(user.lastErrors.keys)

        // 从首个未完成句开始往后预取一段（id 连续 1...totalOral）
        var nextId = 1
        while nextId <= Self.totalOral,
              user.completed[nextId] != nil || user.errors[nextId] != nil {
            nextId += 1
        }
        var cursor = nextId
        var added = 0
        while cursor <= Self.totalOral, added < newSentencePrefetch {
            want.insert(cursor)
            added += 1
            cursor += 1
        }

        let missing = want.subtracting(loadedSentenceIds)
        if !force, missing.isEmpty { return }

        guard let data = sentencePackData else { return }
        var newOnes: [Sentence] = []
        newOnes.reserveCapacity(missing.count)
        for id in missing {
            guard let range = sentenceRanges[id],
                  let sentence = MsgPack.decodeSentence(data, range: range) else { continue }
            newOnes.append(sentence)
        }

        if !newOnes.isEmpty {
            sentences = (sentences + newOnes).sorted { $0.id < $1.id }
            loadedSentenceIds.formUnion(newOnes.map(\.id))
        }
        trimLoadedSentences(keeping: want)
    }

    /// 控制内存：只保留「要用到的 + 当前句」，其余丢弃（需要时可再从索引取回）。
    private func trimLoadedSentences(keeping keep: Set<Int>) {
        guard sentences.count > loadedSentenceCap else { return }
        var keepSet = keep
        if let id = currentSentence?.id { keepSet.insert(id) }
        let kept = sentences.filter { keepSet.contains($0.id) }
        guard !kept.isEmpty else { return }
        sentences = kept
        loadedSentenceIds = Set(kept.map(\.id))
    }

    /// 全量口语题库（导出句本等低频操作用，用完即释放）。
    func allOralSentences() -> [Sentence] {
        guard !sentenceRanges.isEmpty, let data = sentencePackData else { return sentences }
        return sentenceRanges.keys.sorted().compactMap { id in
            guard let range = sentenceRanges[id] else { return nil }
            return MsgPack.decodeSentence(data, range: range)
        }
    }

    /// 题库就绪后的收尾：会话序号、阶段判定、渲染第一句、拉起云端同步。
    private func finishBoot() {
        guard !didBoot else { return }
        didBoot = true

        guard let user = currentUser else {
            showSetup = state.users.isEmpty
            // 防御：currentUserId 指向不存在的用户时，回退到首个用户，避免整屏空白
            if state.currentUserId != nil, !state.users.isEmpty {
                state.currentUserId = state.users.first?.id
            }
            return
        }

        // 每次进入软件 = 一次新会话
        updateUser { u in
            u.sessionSeq += 1
            u.listenSessionSeq += 1
        }

        let wasListening = user.phase == "listening"
        if oralFullyDone(user) {
            phase = .listening
            updateUser { $0.phase = "listening" }
            // 仅「口语刚练完的第一次切换」时提示；已经在听力阶段的用户直接继续练
            if !wasListening { showPhaseModal = true }
        } else {
            phase = .oral
            updateUser { $0.phase = "oral" }
        }
        persist(false)
        renderSentence()
        // 若云端同步已先于题库完成并合并了本地进度，此时再渲染一次，把云端最新数据呈现到首屏。
        if pendingSyncRender {
            pendingSyncRender = false
            renderSentence()
        }
        BootTrace.mark("首屏内容渲染完成（当前句已就绪）")

#if DEBUG
        showDrawer = ProcessInfo.processInfo.environment["OE_SHOW_DRAWER"] == "1"
        applyDebugPhaseOverrideIfNeeded()
#endif
    }

    #if DEBUG
    /// 调试用：OE_FORCE_LISTEN=1 可跳过 15000 句口语进度直接进听力阶段，
    /// 便于在模拟器验证听力布局（不影响 Release，也不改变正常启动路径）。
    private func applyDebugPhaseOverrideIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        if env["OE_SHOW_DRAWER"] == "1" { showDrawer = true }
        if env["OE_EXPORT_MD"] == "1" {
            // 导出验样：把句本 .docx 落盘到 Documents，便于核对格式
            debugWriteDocxSample()
        }
        if env["OE_FAKE_ORAL_WRONG"] == "1" {
            // 模拟口语说错一次（旧行为钩子，保持兼容）
            oralWrongCount = 2
        }
        if let demo = env["OE_DEMO_ORAL"], demo == "wrong" || demo == "right" {
            // 反馈区验样：真实走 applyResult，截图核对「说错=彩色批改句 / 说对=英语原句」
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run {
                    guard let self, let sentence = self.currentSentence else { return }
                    if demo == "wrong" {
                        // 用当前句英文改错一个词，制造可辨识的批改标记
                        var words = sentence.en.split(separator: " ").map(String.init)
                        if words.count >= 2 { words[words.count - 2] = "program" }
                        let spoken = words.joined(separator: " ")
                        var result = EvaluateResult()
                        result.correct = false
                        result.comment = "漏了谓语动词，意思不完整。"
                        result.spoken = spoken
                        result.markedText = spoken
                        self.applyResult(spoken: spoken, result: result, sentence: sentence)
                    } else {
                        var result = EvaluateResult()
                        result.correct = true
                        result.comment = "意思正确"
                        result.spoken = sentence.en
                        self.applyResult(spoken: sentence.en, result: result, sentence: sentence)
                    }
                }
            }
        }
        guard env["OE_FORCE_LISTEN"] == "1", currentUser != nil else { return }
        phase = .listening
        updateUser { $0.phase = "listening" }
        persist()
        if let listen = AppStorage.shared.loadSentencePackFast(name: "listening") {
            listenSentences = listen.sentences
        }
        renderListenSentence()
        if env["OE_DEMO_LISTEN"] == "1" {
            // 听力答对验样：核对通过后揭示的中英文（中文应为 zhText，句尾无「。」）
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await MainActor.run {
                    guard let self, let sentence = self.currentSentence else { return }
                    var result = EvaluateResult()
                    result.correct = true
                    result.comment = "复述正确"
                    result.spoken = sentence.en
                    self.applyListenResult(spoken: sentence.en, result: result, sentence: sentence)
                }
            }
        }
        if env["OE_FAKE_FEEDBACK"] == "1" {
            // 模拟听力答错后的真实展示：不揭示中英文原句，仅提示重试
            coversOn = true
            correctionText = ""
            altsText = ""
            markedTextPlain = ""
            hintText = "再听一遍，按原句复述"
        }
    }
#endif

    func handleForeground() {
        AudioService.shared.activateSession()
    }

    // MARK: - 用户

    var currentUser: User? {
        guard let id = state.currentUserId else { return nil }
        return state.users.first { $0.id == id }
    }

    func updateUser(_ mutate: (inout User) -> Void) {
        guard let id = state.currentUserId,
              let index = state.users.firstIndex(where: { $0.id == id }) else { return }
        mutate(&state.users[index])
    }

    func replaceUser(_ user: User) {
        guard let index = state.users.firstIndex(where: { $0.id == user.id }) else { return }
        state.users[index] = user
    }

    func persist(_ markDirtyFlag: Bool = true) {
        // 先落脏标记再写 state：即使中途被杀，也宁可多提交一次，不会漏提交
        if markDirtyFlag, let id = state.currentUserId {
            markDirty(userID: id)
        }
        storage.saveState(state)
    }

    func addUser(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let user = User.empty(name: trimmed)
        state.users.append(user)
        state.currentUserId = user.id
        showSetup = false
        showDrawer = false
        persist(false)
        renderSentence()
        // 原版 adoptCloudUser：新建同名用户时若云端已有该用户名进度，直接认领并合并。
        Task { await enqueueSync { await self.adoptCloudUser(userID: user.id) } }
    }

    /// 新建用户后认领云端同名进度（与 src/app.js adoptCloudUser 对齐）。
    func adoptCloudUser(userID: String) async {
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline else { return }
        guard let index = state.users.firstIndex(where: { $0.id == userID }) else { return }
        let local = state.users[index]
        let name = local.name

        switch await CloudService.shared.pull(name: name) {
        case .failed:
            // 拉取失败时绝不能推送，否则会用空进度覆盖云端旧数据。
            showToast("云端进度获取失败，请稍后重新添加该用户")
            return
        case .absent:
            // 云端没有该用户：新建空进度并上传，占据该用户名
            if let ts = await CloudService.shared.push(user: local) {
                cloudSync.dirtyUserIds.removeAll { $0 == userID }
                cloudSync.userStamps[name] = ts
                saveCloudSync()
                flashCloudHint()
            }
        case .found(let remote):
            let merged = CloudService.shared.merge(local: local, remote: remote)
            applyMergedUser(merged, localID: userID, render: true)
            cloudSync.dirtyUserIds.removeAll { $0 == userID }
            saveCloudSync()
            flashCloudHint()
            showToast("已恢复「\(local.name)」云端进度：完成 \(stats(local).done) 句")
        }
    }

    /// 串行闸门：所有云端写读排队执行，既不并发也不丢弃请求。
    private var syncChain: Task<Void, Never> = Task {}
    /// 上次同步启动时间（用于合并启动时的重复触发）
    private var lastSyncStartedAt: CFAbsoluteTime = 0

    private func enqueueSync(_ operation: @escaping () async -> Void) async {
        let previous = syncChain
        let task = Task {
            await previous.value
            await operation()
        }
        syncChain = task
        await task.value
    }

    /// 启动后自动拉取云端进度并合并（不阻塞首屏）。
    func syncOnBoot() async {
        Task { await syncCloudInBackground() }
    }

    /// 两个时间戳是否表示同一时刻（本地写 Z、云端回 +00:00，不能直接比字符串）
    private static func sameInstant(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (l?, r?):
            if let dl = CloudService.timestampDate(l), let dr = CloudService.timestampDate(r) {
                return dl == dr
            }
            return l == r
        default: return false
        }
    }

    /// 两份进度是否有实质差异（数量、错句时间、阶段、语言偏好等，比较是对称的）。
    private func progressDiffers(_ lhs: User, _ rhs: User) -> Bool {
        if lhs.completed.count != rhs.completed.count { return true }
        if lhs.corrected.count != rhs.corrected.count { return true }
        if lhs.listenCompleted.count != rhs.listenCompleted.count { return true }
        if lhs.listenCorrected.count != rhs.listenCorrected.count { return true }
        if lhs.errors.count != rhs.errors.count { return true }
        if lhs.listenErrors.count != rhs.listenErrors.count { return true }
        if lhs.lifetimeErrors != rhs.lifetimeErrors { return true }
        if lhs.listenLifetimeErrors != rhs.listenLifetimeErrors { return true }
        if lhs.phase != rhs.phase { return true }
        if lhs.listenRetellEn != rhs.listenRetellEn { return true }
        if lhs.sessionSeq != rhs.sessionSeq { return true }
        if lhs.listenSessionSeq != rhs.listenSessionSeq { return true }
        for (id, rec) in lhs.errors.storage {
            if let other = rhs.errors[id], other.at != rec.at { return true }
            if let other = rhs.errors[id], other.doneCount != rec.doneCount { return true }
        }
        for (id, rec) in lhs.listenErrors.storage {
            if let other = rhs.listenErrors[id], other.at != rec.at { return true }
            if let other = rhs.listenErrors[id], other.doneCount != rec.doneCount { return true }
        }
        return false
    }

    /// 把本地暂存的所有脏用户进度提交到云端。
    /// - 提交前先与云端合并，避免多设备场景下用旧快照覆盖云端更新的进度；
    /// - 提交后只清除「提交期间没有新变更」的脏标记，避免漏掉最后一两句。
    private func pushPendingUsers() async {
        // 清理已删除用户残留的脏标记，否则会永远显示「未云同步」
        let existingIDs = Set(state.users.map(\.id))
        cloudSync.dirtyUserIds.removeAll { !existingIDs.contains($0) }
        guard !cloudSync.dirtyUserIds.isEmpty else {
            saveCloudSync()
            flashCloudHint()
            return
        }
        BootTrace.mark("开始推送 \(cloudSync.dirtyUserIds.count) 个用户的进度")

        for _ in 0..<3 {
            let pendingIDs = cloudSync.dirtyUserIds
            guard !pendingIDs.isEmpty else { break }
            var stillPending: [String] = []

            for id in pendingIDs {
                guard let snapshot = state.users.first(where: { $0.id == id }) else { continue }

                // 提交前先合并云端：拿不到云端就不推，绝不用旧快照覆盖
                var toPush = snapshot
                if cloudSync.pendingReset {
                    // 题库改版后的首次回写：云端是旧题库的进度（句子 id 已错位），
                    // 必须直接用本地空进度覆盖，绝不能先合并，否则旧进度会被原样推回去。
                    BootTrace.mark("题库改版：跳过云端合并，直接覆盖")
                } else {
                    switch await CloudService.shared.pull(name: snapshot.name) {
                    case .found(let remote):
                        let merged = CloudService.shared.merge(local: snapshot, remote: remote)
                        if progressDiffers(snapshot, merged) {
                            toPush = merged
                            applyMergedUser(merged, localID: id, render: false)
                        }
                    case .absent:
                        break
                    case .failed:
                        stillPending.append(id)
                        continue
                    }
                }

                guard let ts = await CloudService.shared.push(user: toPush) else {
                    stillPending.append(id)
                    continue
                }
                cloudSync.userStamps[toPush.name] = ts

                // 提交期间用户可能又练了：内容变了就保留脏标记，进入下一轮补推
                if let latest = state.users.first(where: { $0.id == id }),
                   progressDiffers(toPush, latest) {
                    stillPending.append(id)
                }
            }

            // 合并而不是覆盖：保留本轮期间新产生的脏标记（例如用户切到另一个用户继续练）
            let newlyDirty = Set(cloudSync.dirtyUserIds).subtracting(Set(pendingIDs))
            cloudSync.dirtyUserIds = Array(Set(stillPending).union(newlyDirty))
            if cloudSync.dirtyUserIds.isEmpty { break }
        }

        cloudSync.lastAction = "push"
        cloudSync.lastResult = cloudSync.dirtyUserIds.isEmpty ? "ok" : "failed"
        cloudSync.lastAt = CloudService.timestamp()
        saveCloudSync()
        flashCloudHint()
        BootTrace.mark("推送结束，剩余 \(cloudSync.dirtyUserIds.count) 个用户待提交")
        if !cloudSync.dirtyUserIds.isEmpty {
            showToast("云同步提交失败，下次退出会重试")
        }
    }

    /// 应用进入后台（用户退出到桌面/切走）：把本地暂存进度一次性提交云端。
    /// 也用于 App 被系统直接杀掉前的兜底（.inactive 阶段）。
    func handleEnterBackground() async {
        // 退场前先把异步写入队列里的 state 落盘，避免上滑强杀丢最后几句进度
        storage.flushState()
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline else { return }
        guard !cloudSync.dirtyUserIds.isEmpty else { return }
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "cloud-push")
        await enqueueSync { await self.pushPendingUsers() }
        UIApplication.shared.endBackgroundTask(taskID)
        CloudService.shared.flushLogs()
    }

    /// 切换用户后立即同步该用户（跳过启动时 3 秒去抖）。
    func syncCurrentUserNow() async {
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline, !state.users.isEmpty else { return }
        lastSyncStartedAt = CFAbsoluteTimeGetCurrent()
        await enqueueSync { await self.performCloudSync() }
    }

    /// 回到前台/启动完成：后台把云端进度拉回本地，并更新本地暂存。
    /// 所有云端操作经串行闸门执行，不会被并发调用丢弃，也不会与提交冲突。
    func syncCloudInBackground() async {
        #if DEBUG
        // 验样模式（反馈区 / 听力阶段）跳过同步，避免云端合并重渲染冲掉验样结果
        let debugEnv = ProcessInfo.processInfo.environment
        if debugEnv["OE_DEMO_ORAL"] != nil || debugEnv["OE_FORCE_LISTEN"] == "1" { return }
        #endif
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline else { return }
        guard !state.users.isEmpty else { return }
        // 启动时 finishBoot 与 scenePhase=.active 会同时触发；回到前台也不宜频繁打网络
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastSyncStartedAt < 15 { return }
        lastSyncStartedAt = now
        await enqueueSync { await self.performCloudSync() }
    }

    private func performCloudSync() async {
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline, !state.users.isEmpty else { return }
        BootTrace.mark("云端同步开始（不阻塞首屏）")
        // 只同步当前用户：进度是单条 state 记录（无法按阶段再拆分），但可避免多用户串行拉取的额外耗时；
        // 其它用户在切换时按需同步（见 syncCurrentUserNow）。
        // 题库改版：直接把本地已清空的进度覆盖到云端，绝不再拉取旧题库的进度
        if cloudSync.pendingReset {
            BootTrace.mark("题库改版：用空进度覆盖云端")
            await pushPendingUsers()
            if cloudSync.dirtyUserIds.isEmpty {
                cloudSync.pendingReset = false
                saveCloudSync()
            }
            return
        }
        guard let current = currentUser else { return }
        let names = [current.name]

        // 只取 updated_at（响应约 100 字节、一次往返）。实测这条链路上传 30KB state
        // 比多一次往返更慢（TCP 慢启动 + 高 RTT），所以保持「小请求探测 + 按需拉全量」。
        guard let stamps = await CloudService.shared.pullStamps(names: names) else {
            BootTrace.mark("云端同步失败（网络不可达）")
            return
        }
        let changed = names.filter { name in
            guard let remote = stamps[name] else { return false }
            return !Self.sameInstant(cloudSync.userStamps[name], remote)
        }
        BootTrace.mark("云端状态检查完成，需拉取 \(changed.count)/\(names.count) 个用户")

        if !changed.isEmpty {
            let result = await CloudService.shared.pullStates(names: changed)
            // 拉取失败绝不能记录 stamp，否则该用户会被永久跳过同步
            guard result.ok else {
                BootTrace.mark("拉取完整进度失败，下次启动重试")
                return
            }
            BootTrace.mark("已取回 \(result.users.count) 个用户的完整进度")
            for (name, remote) in result.users {
                guard let local = state.users.first(where: { $0.name == name }) else { continue }
                let merged = CloudService.shared.merge(local: local, remote: remote)
                if progressDiffers(local, merged) {
                    applyMergedUser(merged, localID: local.id, render: true)
                }
                // 只有真正取回该用户的完整进度，才记录 stamp；否则下次会永久跳过
                if let stamp = stamps[name] {
                    cloudSync.userStamps[name] = stamp
                }
            }
        }

        // 第二步：把本地新练的进度推上去（退出时也会走同样的提交，这里兜底补推）。
        if !cloudSync.dirtyUserIds.isEmpty {
            BootTrace.mark("启动时把本地新进度推到云端")
            await pushPendingUsers()
        }

        cloudSync.lastAction = "pull"
        cloudSync.lastResult = "ok"
        cloudSync.lastAt = CloudService.timestamp()
        saveCloudSync()
        flashCloudHint()
        BootTrace.mark("云端同步结束（本地已是最新）")
    }

    private func saveCloudSync() {
        storage.saveCloudSync(cloudSync)
    }

    private func markDirty(userID: String) {
        guard Keys.hasSupabase else { return }
        guard !cloudSync.dirtyUserIds.contains(userID) else { return }
        cloudSync.dirtyUserIds.append(userID)
        cloudSync.lastResult = "pending"
        saveCloudSync()
        flashCloudHint()
    }

    /// 应用云端合并结果。
    /// render=true 会刷新当前句子，但用户正在录音/处理时不打断，只更新数据（下次交互再渲染）。
    private func applyMergedUser(_ merged: User, localID: String, render: Bool) {
        guard let index = state.users.firstIndex(where: { $0.id == localID }) else { return }
        var value = merged
        value.id = state.users[index].id
        value.name = state.users[index].name
        let isCurrent = state.currentUserId == localID
        state.users[index] = value
        if isCurrent {
            phase = value.phase == "listening" && oralFullyDone(value) ? .listening : .oral
            // 听力题库未加载时 renderSentence 会先提示并异步补加载
            if phase == .listening { renderSentence() }
            // 云端可能带来新的复习/错句：按需补齐题库窗口
            ensureSentenceWindow()
        }
        // 合并结果来自云端，不需要再标脏
        persist(false)
        guard render, isCurrent else { return }
        // 题库尚未解码完成（同步先于题库返回）：先不渲染，等 finishBoot 渲染首屏时再补一次
        if sentences.isEmpty {
            pendingSyncRender = true
            return
        }
        // 正在答题：不换句打断用户（合并后的数据已通过 @Published 刷新界面，句子区维持当前句）
        if isRecording || awaitingNext || isThinking { return }
        renderSentence()
        let summary = stats(value)
        showToast("已同步「\(value.name)」云端进度：完成 \(summary.done) 句")
    }

    func switchUser(_ id: String) {
        guard id != state.currentUserId else {
            showDrawer = false
            return
        }
        state.currentUserId = id
        updateUser { u in
            u.sessionSeq += 1
            u.listenSessionSeq += 1
        }
        // 切换用户不是练习进度变更，不标记待提交
        persist(false)
        if let user = currentUser {
            phase = user.phase == "listening" && oralFullyDone(user) ? .listening : .oral
        }
        // 听力题库未加载时 renderSentence 会先提示「正在准备听力题库…」并异步补加载
        renderSentence()
        showDrawer = false
        // 启动时只同步了当时登录的用户，切换后立即同步目标用户的云端进度
        Task { await syncCurrentUserNow() }
    }

    func deleteCurrentUser() {
        guard let id = state.currentUserId else { return }
        let removedName = state.users.first(where: { $0.id == id })?.name
        state.users.removeAll { $0.id == id }
        state.currentUserId = state.users.first?.id
        // 删除后清掉待提交标记，否则会永远停留在「未云同步」并反复重试失败
        cloudSync.dirtyUserIds.removeAll { $0 == id }
        if let removedName { cloudSync.userStamps.removeValue(forKey: removedName) }
        saveCloudSync()
        flashCloudHint()
        persist(false)
        if state.currentUserId == nil {
            showSetup = true
            currentSentence = nil
        } else {
            renderSentence()
        }
    }

    // MARK: - 统计

    func stats(_ user: User) -> (errors: Int, done: Int, total: Int, pct: Double) {
        if user.phase == "listening" {
            let limit = Self.totalListen
            let completedFirst = user.listenCompleted.keys.filter { $0 <= limit && user.listenCorrected[$0] == nil }.count
            let corrected = user.listenCorrected.keys.filter { $0 <= limit }.count
            let errors = user.listenErrors.keys.filter { $0 <= limit }.count
            let done = user.listenCompleted.keys.filter { $0 <= limit }.count
            let total = limit
            let pct = total + errors > 0 ? Double(completedFirst + corrected) / Double(total + errors) * 100 : 0
            return (errors, done, total, pct)
        }
        let limit = Self.totalOral
        let completedFirst = user.completed.keys.filter { $0 <= limit && user.corrected[$0] == nil }.count
        let corrected = user.corrected.keys.filter { $0 <= limit }.count
        let errors = user.errors.keys.filter { $0 <= limit }.count
        let done = user.completed.keys.filter { $0 <= limit }.count
        let total = limit
        let pct = total + errors > 0 ? Double(completedFirst + corrected) / Double(total + errors) * 100 : 0
        return (errors, done, total, pct)
    }

    func allDone(_ user: User) -> Bool {
        user.completed.keys.filter { $0 <= Self.totalOral }.count >= Self.totalOral
    }

    /// 口语阶段真正练完：15000 句全部通过 **且** 错句二次复习（finalReview）全部完成。
    /// 只用 completed 数量判断会让「错句还没复习完」的用户被提前送进听力阶段。
    func oralFullyDone(_ user: User) -> Bool {
        guard allDone(user) else { return false }
        let pending = ReviewEngine.pendingFinalReview(errors: user.errors,
                                                      lastErrors: user.lastErrors,
                                                      finalReviewDone: user.finalReviewDone)
        return pending.isEmpty
    }

    func allListenDone(_ user: User) -> Bool {
        user.listenCompleted.keys.filter { $0 <= Self.totalListen }.count >= Self.totalListen
    }

    // MARK: - 选句（口语）

    func renderSentence() {
        // 相位切换模态框展示时，不覆盖其后的提示文案
        if showPhaseModal { return }
        // 正在答题/等待进入下一句时，不要换句打断用户（云端合并等外部刷新只更新数据，句子区维持当前句）
        if isRecording || awaitingNext || isThinking { return }
        // 自动进入下一句的等待窗口结束后，允许再次录音
        isWaitingAdvance = false
        // 口语题库是按需加载（字节索引+滑动窗口）：每次渲染前确保要用的句子在内存
        ensureSentenceWindow()
        if phase == .listening {
            renderListenSentence()
            return
        }
        advanceTask?.cancel()
        clearFeedback()
        showMarking = false
        let sentence = nextSentence()
        currentSentence = sentence
        guard let sentence else {
            if isLoadingSentences {
                hintText = "正在准备题库…"
                return
            }
            if let user = currentUser, oralFullyDone(user) {
                // 全部句子已练完：显示相位模态框，等待用户确认进入听力
                showPhaseModal = true
                hintText = "口语句子已全部练完，准备进入听力练习"
                return
            }
            hintText = "暂无练习句子。"
            return
        }
        guard let user = currentUser else { return }
        let daily = user.dailyReview.first == sentence.id
        if currentFinalReview {
            hintText = "全部句子已练完，最后再把错句过一遍"
        } else if daily {
            hintText = "错句复习"
        } else {
            hintText = ""
        }
        awaitingNext = false
        // 口语练习：新句重置说错计数，先只显示中文；说对才揭示英文原句
        oralWrongCount = 0
        coversOn = true
        AudioService.shared.warmUp()
    }

    private func nextSentence() -> Sentence? {
        guard var user = currentUser else { return nil }
        ensureSession(&user)
        replaceUser(user)
        currentFinalReview = false

        if user.finalReviewActive {
            currentFinalReview = true
            if let id = ReviewEngine.pendingFinalReview(errors: user.errors,
                                                        lastErrors: user.lastErrors,
                                                        finalReviewDone: user.finalReviewDone).first {
                return sentences.first { $0.id == id }
            }
            return nil
        }

        if let id = user.dailyReview.first {
            if let hit = sentences.first(where: { $0.id == id }) {
                return hit
            }
            // 无效 id 跳过
            mutateUserDailyReviewRemove(id)
            return nextSentence()
        }

        if let fresh = sentences.first(where: { user.completed[$0.id] == nil && user.errors[$0.id] == nil }) {
            return fresh
        }

        let pending = ReviewEngine.pendingFinalReview(errors: user.errors,
                                                    lastErrors: user.lastErrors,
                                                    finalReviewDone: user.finalReviewDone)
        if !pending.isEmpty {
            mutateUserFinalReviewActive(true)
            currentFinalReview = true
            return sentences.first { $0.id == pending[0] }
        }
        return nil
    }

    private func mutateUserDailyReviewRemove(_ id: Int) {
        guard let index = state.users.firstIndex(where: { $0.id == currentUser?.id }),
              var u = currentUser else { return }
        u.dailyReview.removeAll { $0 == id }
        state.users[index] = u
    }

    private func mutateUserFinalReviewActive(_ active: Bool) {
        guard let index = state.users.firstIndex(where: { $0.id == currentUser?.id }),
              var u = currentUser else { return }
        u.finalReviewActive = active
        state.users[index] = u
    }

    private func ensureSession(_ user: inout User) {
        let today = DateHelper.todayString()
        if user.lastBuiltSession == user.sessionSeq && user.lastSessionDate == today { return }
        if user.finalReviewActive {
            user.dailyReview = []
            user.tomorrowReview = []
        } else {
            user.dailyReview = ReviewEngine.buildReviewQueue(errors: user.errors,
                                                             tomorrowReview: user.tomorrowReview,
                                                             sessionSeq: user.sessionSeq,
                                                             now: DateHelper.nowMillis())
            user.tomorrowReview = []
        }
        user.lastBuiltSession = user.sessionSeq
        user.lastSessionDate = today
    }

    // MARK: - 选句（听力）

    func renderListenSentence() {
        advanceTask?.cancel()
        awaitingNext = false
        clearFeedback()
        showMarking = false
        // 听力题库还在后台解析：不展示「暂无听力句子」的错误空态，等加载完成后再补渲染
        if listenSentences.isEmpty {
            currentSentence = nil
            coversOn = false
            hintText = "正在准备听力题库…"
            guard !isLoadingListeningPack else { return }
            isLoadingListeningPack = true
            Task { [weak self] in
                guard let self else { return }
                await self.reloadListeningPack()
                self.isLoadingListeningPack = false
                guard self.phase == .listening, self.currentSentence == nil else { return }
                if self.listenSentences.isEmpty {
                    self.hintText = "听力题库加载失败，请重启 App"
                } else {
                    self.renderListenSentence()
                }
            }
            return
        }
        let sentence = nextListenSentence()
        currentSentence = sentence
        guard let user = currentUser else { return }
        listenMode = user.listenRetellEn ? "en" : "zh"
        guard let sentence else {
            coversOn = false
            hintText = ""
            if allListenDone(user) {
                hintText = "\(Self.totalListen) 句听力已全部完成。"
            } else {
                hintText = "暂无听力句子。"
            }
            return
        }
        let daily = user.listenDailyReview.first == sentence.id
        if currentListenFinalReview {
            hintText = "全部听力句子已练完，最后再把错句过一遍"
        } else if daily {
            hintText = "错句复习"
        } else {
            hintText = ""
        }
        coversOn = true
        AudioService.shared.warmUp()
        playCurrentAudio()
    }

    private func nextListenSentence() -> Sentence? {
        guard var user = currentUser else { return nil }
        ensureListenSession(&user)
        replaceUser(user)
        currentListenFinalReview = false

        if user.listenFinalReviewActive {
            currentListenFinalReview = true
            if let id = ReviewEngine.pendingFinalReview(errors: user.listenErrors,
                                                        lastErrors: user.listenLastErrors.mapValues { $0.spoken },
                                                        finalReviewDone: user.listenFinalReviewDone).first {
                return listenSentences.first { $0.id == id }
            }
            return nil
        }

        if let id = user.listenDailyReview.first {
            if let hit = listenSentences.first(where: { $0.id == id }) {
                return hit
            }
            mutateListenDailyReviewRemove(id)
            return nextListenSentence()
        }

        if let fresh = listenSentences.first(where: { user.listenCompleted[$0.id] == nil && user.listenErrors[$0.id] == nil }) {
            return fresh
        }

        let lastMap = user.listenLastErrors.mapValues { $0.spoken }
        let pending = ReviewEngine.pendingFinalReview(errors: user.listenErrors,
                                                    lastErrors: lastMap,
                                                    finalReviewDone: user.listenFinalReviewDone)
        if !pending.isEmpty {
            mutateListenFinalReviewActive(true)
            currentListenFinalReview = true
            return listenSentences.first { $0.id == pending[0] }
        }
        return nil
    }

    private func mutateListenDailyReviewRemove(_ id: Int) {
        guard let index = state.users.firstIndex(where: { $0.id == currentUser?.id }),
              var u = currentUser else { return }
        u.listenDailyReview.removeAll { $0 == id }
        state.users[index] = u
    }

    private func mutateListenFinalReviewActive(_ active: Bool) {
        guard let index = state.users.firstIndex(where: { $0.id == currentUser?.id }),
              var u = currentUser else { return }
        u.listenFinalReviewActive = active
        state.users[index] = u
    }

    private func ensureListenSession(_ user: inout User) {
        let today = DateHelper.todayString()
        if user.listenLastBuiltSession == user.listenSessionSeq && user.listenLastSessionDate == today { return }
        if user.listenFinalReviewActive {
            user.listenDailyReview = []
            user.listenTomorrowReview = []
        } else {
            user.listenDailyReview = ReviewEngine.buildReviewQueue(errors: user.listenErrors,
                                                                   tomorrowReview: user.listenTomorrowReview,
                                                                   sessionSeq: user.listenSessionSeq,
                                                             now: DateHelper.nowMillis())
            user.listenTomorrowReview = []
        }
        user.listenLastBuiltSession = user.listenSessionSeq
        user.listenLastSessionDate = today
    }

    // MARK: - 播放（听力 / 复播）

    func playCurrentAudio(replay: Bool = false) {
        guard let sentence = currentSentence else { return }
        if phase == .listening && !replay { awaitingNext = false }
        isPlaying = true
        // 语速全部由 TTS 模型的 speech_rate 参数控制（不做播放变速），保证吐词清晰。
        // -3（0.97x）为上一版语速；听力阶段在此基础上整体再降 0.15x → -18（0.82x），口语复播保持原速。
        let speechRate = phase == .listening ? -18 : -3
        Task {
            let result = await TTSService.shared.speak(sentence.en, speechRate: speechRate)
            isPlaying = false
            if !result.ok {
                switch result.reason {
                case "cancelled":
                    // 被「按下麦克风打断播放」取消：正常行为，不提示
                    return
                case "missing-key":
                    hintText = "语音合成失败：未配置豆包密钥"
                default:
                    hintText = "语音播放失败，请重试"
                }
                return
            }
            guard phase == .listening else { return }
            if !awaitingNext {
                hintText = listenMode == "zh" ? "请用中文说出这句话的意思" : "请用英文复述"
            }
        }
    }

    // MARK: - 录音（口语）

    func startRecording() {
        // 说对后的自动进句窗口内不接受新录音，避免录音过程中被换句
        guard !isWaitingAdvance, currentSentence != nil, !isThinking else { return }
        // 按下麦克风即打断正在播放的 TTS（原版行为），否则喇叭声音会被一起录进去
        TTSService.shared.stop()
        recordSentence = currentSentence
        // 先切 UI 状态（引擎已预热，开关是 O(1)），按下即出效果、立即开始采集
        isRecording = true
        clearFeedback()
        showMarking = false
        if !AudioService.shared.startRecording() {
            recordSentence = nil
            isRecording = false
            showToast("麦克风不可用，请检查权限")
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        let (samples, rate) = AudioService.shared.stopRecording()
        // 用按下时的句子快照判题：即使期间界面被刷新换句，也不会判到别的句子上
        let sentence = recordSentence ?? currentSentence
        recordSentence = nil
        guard let sentence else { return }
        guard !samples.isEmpty else {
            hintText = "没听清，请再说一次"
            return
        }
        isThinking = true
        Task {
            let asr = await ASRService.shared.recognize(samples: samples, sampleRate: rate, language: "en-US")
            guard asr.ok else {
                isThinking = false
                hintText = asr.reason == "silence" ? "没听清，请再说一次" : "识别失败，请再试一次"
                return
            }
            let result = await CorrectionService.shared.judgeOral(spoken: asr.text, sentence: sentence)
            isThinking = false
            applyResult(spoken: asr.text, result: result, sentence: sentence)
        }
    }

    func startListeningRecording() {
        guard currentSentence != nil, !isThinking, !awaitingNext else { return }
        TTSService.shared.stop()
        recordSentence = currentSentence
        isRecording = true
        clearFeedback()
        if !AudioService.shared.startRecording() {
            recordSentence = nil
            isRecording = false
            showToast("麦克风不可用，请检查权限")
        }
    }

    func stopListeningRecording() {
        guard isRecording else { return }
        isRecording = false
        let (samples, rate) = AudioService.shared.stopRecording()
        let sentence = recordSentence ?? currentSentence
        recordSentence = nil
        guard let sentence else { return }
        guard !samples.isEmpty else {
            hintText = "没听清，请再说一次"
            return
        }
        let mode = listenMode
        let language = mode == "zh" ? "zh-CN" : "en-US"
        isThinking = true
        Task {
            let asr = await ASRService.shared.recognize(samples: samples, sampleRate: rate, language: language)
            guard asr.ok else {
                isThinking = false
                hintText = asr.reason == "silence" ? "没听清，请再说一次" : "识别失败，请再试一次"
                return
            }
            let result: EvaluateResult
            if mode == "zh" {
                result = await CorrectionService.shared.judgeListenZh(spoken: asr.text, sentence: sentence)
            } else {
                result = await CorrectionService.shared.judgeListenEn(spoken: asr.text, sentence: sentence)
            }
            isThinking = false
            applyListenResult(spoken: asr.text, result: result, sentence: sentence)
        }
    }

    // MARK: - 口语结果应用

    private func applyResult(spoken: String, result: EvaluateResult, sentence: Sentence) {
        guard var user = currentUser else { return }

        if result.chinese {
            showMarking = true
            showingPassedOriginal = false
            correctionText = "请说英文"
            markedSegments = []
            markedTextPlain = spoken
            hintText = "只识别英语，请根据中文说出对应英文"
            coversOn = true
            return
        }

        if result.correct {
            let wasError = user.errors[sentence.id] != nil
            if currentFinalReview {
                user.finalReviewDone[sentence.id] = true
                user.completed[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                if wasError {
                    user.corrected[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                }
                user.errors.removeValue(forKey: sentence.id)
            } else if let rec = user.errors[sentence.id], !rec.initialPassed, rec.doneCount == 0 {
                // 当场练到通过：保留错句，24 小时后再复习一次。
                var updated = rec
                updated.initialPassed = true
                updated.lastSpoken = spoken
                user.errors[sentence.id] = updated
            } else {
                user.completed[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                if wasError {
                    user.corrected[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                }
                user.errors.removeValue(forKey: sentence.id)
            }
            user.dailyReview.removeAll { $0 == sentence.id }
            replaceUser(user)
            persist()
            // 通过：反馈区显示英语原句（大字号 + 黑色），句子区只留中文
            showingPassedOriginal = true
            coversOn = true
            showMarking = false
            markedSegments = []
            markedTextPlain = ""
            correctionText = sentence.en
            altsText = sentence.alts.isEmpty ? "" : "也可以说：\(sentence.alts.joined(separator: "  /  "))"
            hintText = result.comment.isEmpty ? "意思正确" : result.comment
            advanceTask?.cancel()
            isWaitingAdvance = true
            advanceTask = Task {
                #if DEBUG
                // 验样模式下延长停留，便于截图核对「说对=英语原句」
                let delay: UInt64 = ProcessInfo.processInfo.environment["OE_DEMO_ORAL"] != nil
                    ? 8_000_000_000 : 700_000_000
                #else
                let delay: UInt64 = 700_000_000
                #endif
                try? await Task.sleep(nanoseconds: delay)
                if !Task.isCancelled {
                    isWaitingAdvance = false
                    renderSentence()
                }
            }
            return
        }

        // 错误：停在当前句，练到通过才继续
        if let rec = user.errors[sentence.id] {
            var updated = rec
            updated.lastSpoken = spoken
            updated.markedText = result.markedText
            updated.at = DateHelper.nowMillis()
            user.errors[sentence.id] = updated
        } else {
            user.lifetimeErrors += 1
            user.errors[sentence.id] = ErrorRecord(
                repeatsLeft: 1,
                doneCount: 0,
                initialPassed: false,
                errorAt: DateHelper.nowMillis(),
                errorDate: DateHelper.todayString(),
                firstDoneDate: "",
                dueSession: user.sessionSeq + 1,
                lastSpoken: spoken,
                markedText: result.markedText,
                at: DateHelper.nowMillis()
            )
        }
        user.lastErrors[sentence.id] = result.markedText
        replaceUser(user)
        persist()
        // 口语说错：反馈区显示彩色批改句（错词标红+删除线、正确词标绿），不显示英语原句
        showingPassedOriginal = false
        oralWrongCount += 1
        coversOn = true
        showMarking = true
        markedSegments = Evaluator.markedSegments(spoken: result.spoken.isEmpty ? spoken : result.spoken,
                                                  sentence: sentence)
        correctionText = ""
        markedTextPlain = result.markedText
        altsText = ""
        hintText = result.comment.isEmpty ? "请再试一次，练到通过才继续" : result.comment
    }

    // MARK: - 听力结果应用

    private func applyListenResult(spoken: String, result: EvaluateResult, sentence: Sentence) {
        guard var user = currentUser else { return }

        if result.english {
            showMarking = true
            correctionText = listenMode == "en" ? "请说英文" : "请说中文"
            markedSegments = []
            markedTextPlain = "\(spoken)（语种错误：\(listenMode == "en" ? "请说英文" : "请说中文")）"
            hintText = listenMode == "en" ? "当前句请用英文复述" : "当前句请用中文说出意思"
            markListenWrong(&user, sentence: sentence, spoken: spoken, markedText: markedTextPlain)
            replaceUser(user)
            persist()
            coversOn = true
            return
        }

        if result.correct {
            let wasError = user.listenErrors[sentence.id] != nil
            if currentListenFinalReview {
                user.listenFinalReviewDone[sentence.id] = true
                user.listenCompleted[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                if wasError {
                    user.listenCorrected[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                }
                user.listenErrors.removeValue(forKey: sentence.id)
            } else if let rec = user.listenErrors[sentence.id], !rec.initialPassed, rec.doneCount == 0 {
                var updated = rec
                updated.initialPassed = true
                updated.lastSpoken = spoken
                user.listenErrors[sentence.id] = updated
            } else {
                user.listenCompleted[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                if wasError {
                    user.listenCorrected[sentence.id] = Completion(at: DateHelper.nowMillis(), spoken: spoken)
                }
                user.listenErrors.removeValue(forKey: sentence.id)
            }
            user.listenDailyReview.removeAll { $0 == sentence.id }
            replaceUser(user)
            persist()
            coversOn = false
            hintText = result.comment.isEmpty ? "复述正确" : result.comment
            showMarking = false
            awaitingNext = true
            advanceTask?.cancel()
            advanceTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled { advanceListen() }
            }
            return
        }

        markListenWrong(&user, sentence: sentence, spoken: spoken, markedText: result.markedText)
        replaceUser(user)
        persist()
        // 未通过前不揭示中英文原句：听力答错只提示重试，答对才显示原句并进入下一句
        coversOn = true
        showMarking = false
        correctionText = ""
        markedSegments = []
        markedTextPlain = ""
        altsText = ""
        hintText = result.comment.isEmpty ? "再听一遍，按原句复述" : result.comment
    }

    private func markListenWrong(_ user: inout User, sentence: Sentence, spoken: String, markedText: String) {
        let existing = user.listenErrors[sentence.id]
        if existing == nil { user.listenLifetimeErrors += 1 }
        let rec = ErrorRecord(
            repeatsLeft: (existing?.repeatsLeft ?? 0) > 0 ? existing!.repeatsLeft : 1,
            doneCount: existing?.doneCount ?? 0,
            initialPassed: existing?.initialPassed ?? false,
            errorAt: existing?.errorAt ?? DateHelper.nowMillis(),
            errorDate: existing?.errorDate ?? DateHelper.todayString(),
            firstDoneDate: existing?.firstDoneDate ?? "",
            dueSession: user.listenSessionSeq + 1,
            lastSpoken: spoken,
            markedText: markedText,
            at: DateHelper.nowMillis(),
            mode: listenMode
        )
        user.listenErrors[sentence.id] = rec
        user.listenLastErrors[sentence.id] = ListenLastError(spoken: spoken, mode: listenMode, at: DateHelper.nowMillis())
    }

    func advanceListen() {
        awaitingNext = false
        updateUser { u in
            u.listenRetellEn.toggle()
        }
        persist()
        renderListenSentence()
    }

    func clearFeedback() {
        showingPassedOriginal = false
        correctionText = ""
        altsText = ""
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: - 云同步（启动 / 切用户 / 退场自动触发，见 syncCloudInBackground / handleEnterBackground）
}

// MARK: - 手动录音分派（由 UI 调用）

extension AppModel {
    func startRecordingForPhase() {
        if phase == .listening {
            startListeningRecording()
        } else {
            startRecording()
        }
    }

    func stopRecordingForPhase() {
        if phase == .listening {
            stopListeningRecording()
        } else {
            stopRecording()
        }
    }
}
