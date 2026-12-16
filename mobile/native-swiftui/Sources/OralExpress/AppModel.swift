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

@MainActor
final class AppModel: ObservableObject {

    /// 全局唯一实例：避免 @StateObject 的 autoclosure 多次求值产生“后台任务跑在废弃实例上”的问题
    static let shared = AppModel()

    // MARK: - 常量

    static let totalOral = 20000
    static let totalListen = 12000

    // MARK: - 持久化

    private let storage = AppStorage.shared
    private var didBoot = false

    @Published private(set) var state: AppState = .empty

    // MARK: - 题库

    @Published private(set) var sentences: [Sentence] = []
    @Published var listenSentences: [Sentence] = []
    /// 题库仍在后台解析中（用于展示加载态而非白屏/空态）
    @Published private(set) var isLoadingSentences = false

    // MARK: - 当前练习状态

    @Published private(set) var currentSentence: Sentence?
    @Published private(set) var currentFinalReview = false
    @Published private(set) var currentListenFinalReview = false

    @Published var phase: Phase = .oral
    @Published var listenMode: String = "en"

    // MARK: - 界面反馈

    @Published var hintText: String = ""
    @Published var correctionText: String = ""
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

    // 录音/判题快照（录音期间界面被云端同步刷新也不跑偏）
    private var recordSentence: Sentence?
    private var recordListening = false
    private var recordSession = 0

    private var advanceTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // MARK: - 生命周期

    init() {
        BootTrace.mark("AppModel.init 入口")
        // 首帧只做毫秒级的本地状态读取；题库解析延后到视图出现后由 startAsyncBoot 触发
        prepareLocalState()
        BootTrace.mark("本地状态就绪（state.json 已读取）")
    }

    /// 视图出现后调用：后台解析题库并完成启动收尾（幂等，可安全重复调用）。
    func startAsyncBoot() {
        guard !didBoot, sentences.isEmpty, !isLoadingSentences else { return }
        startLoadingSentences()
    }

    /// 轻量启动：读 state.json（KB 级），立刻让 UI 有内容可渲染。
    private func prepareLocalState() {
        var loaded = storage.loadState()
        loaded.users = loaded.users.map { $0.normalized() }
        state = loaded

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
            let pack = AppStorage.shared.loadSentencePackFast(name: "sentences")
            BootTrace.mark("题库解码完成（后台线程）")
            await MainActor.run {
                if let pack { self.sentences = pack.sentences }
                self.isLoadingSentences = false
                BootTrace.mark("题库已注入主线程（\(pack?.sentences.count ?? 0) 句）")
                self.finishBoot()
            }
        }
    }

    /// 题库就绪后的收尾：会话序号、阶段判定、渲染第一句、拉起云端同步。
    private func finishBoot() {
        guard !didBoot else { return }
        didBoot = true

        guard let user = currentUser else {
            showSetup = state.users.isEmpty
            return
        }

        // 每次进入软件 = 一次新会话
        updateUser { u in
            u.sessionSeq += 1
            u.listenSessionSeq += 1
        }

        if allDone(user) {
            phase = .listening
            updateUser { $0.phase = "listening" }
        } else {
            phase = .oral
            updateUser { $0.phase = "oral" }
        }
        persist()
        renderSentence()
        BootTrace.mark("首屏内容渲染完成（当前句已就绪）")

#if DEBUG
        showDrawer = ProcessInfo.processInfo.environment["OE_SHOW_DRAWER"] == "1"
        applyDebugPhaseOverrideIfNeeded()
#endif

        // 打开软件先拉一次云端进度，保证换设备/重装后继承老项目线上数据。
        Task { await syncOnBoot() }
    }

    #if DEBUG
    /// 调试用：OE_FORCE_LISTEN=1 可跳过 20000 句口语进度直接进听力阶段，
    /// 便于在模拟器验证听力布局（不影响 Release，也不改变正常启动路径）。
    private func applyDebugPhaseOverrideIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        if env["OE_SHOW_DRAWER"] == "1" { showDrawer = true }
        if env["OE_EXPORT_MD"] == "1" {
            // 导出验样：把 buildMarkdown() 的产物落盘到 Documents，便于核对格式
            let url = AppStorage.shared.documentsURL.appendingPathComponent("export-check.md")
            try? buildMarkdown().write(to: url, atomically: true, encoding: .utf8)
        }
        if env["OE_FAKE_ORAL_WRONG"] == "1" {
            // 模拟口语第 2 次说错：应显示中文 + 英文原句
            oralWrongCount = 2
            coversOn = false
        }
        guard env["OE_FORCE_LISTEN"] == "1", currentUser != nil else { return }
        phase = .listening
        updateUser { $0.phase = "listening" }
        persist()
        renderListenSentence()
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

    func persist() {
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
        persist()
        renderSentence()
        // 原版 adoptCloudUser：新建同名用户时若云端已有该用户名进度，直接认领并合并。
        Task { await adoptCloudUser(userID: user.id) }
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
            showToast("云端进度获取失败，请稍后在用户菜单手动同步")
            return
        case .absent:
            _ = await CloudService.shared.push(user: local)
            return
        case .found(let remote):
            adoptMerge(localID: userID, local: local, remote: remote)
        }
    }

    /// 启动后自动拉取云端进度并合并（等价老项目 syncFromCloudOnBoot）。
    /// 只在云端有数据且确实带来新进度时才落盘，绝不用本地空进度覆盖云端。
    func syncOnBoot() async {
        guard Keys.hasSupabase, NetworkMonitor.shared.isOnline else { return }
        guard let user = currentUser else { return }
        BootTrace.mark("云端同步开始（不阻塞首屏）")
        guard case .found(let remote) = await CloudService.shared.pull(name: user.name) else {
            BootTrace.mark("云端同步结束（无远端数据）")
            return
        }
        BootTrace.mark("云端同步结束（已取回远端进度）")
        let merged = CloudService.shared.merge(local: user, remote: remote)
        let grew = merged.completed.count > user.completed.count
            || merged.corrected.count > user.corrected.count
            || merged.listenCompleted.count > user.listenCompleted.count
            || merged.listenCorrected.count > user.listenCorrected.count
        guard grew else { return }
        adoptMerge(localID: user.id, local: user, remote: remote)
    }

    private func adoptMerge(localID: String, local: User, remote: User) {
        var merged = CloudService.shared.merge(local: local, remote: remote)
        merged.id = local.id
        merged.name = local.name
        guard let currentIndex = state.users.firstIndex(where: { $0.id == localID }) else { return }
        state.users[currentIndex] = merged
        phase = merged.phase == "listening" && allDone(merged) ? .listening : .oral
        if phase == .listening {
            Task { await reloadListeningPack() }
        }
        persist()
        renderSentence()
        let summary = stats(merged)
        showToast("已恢复「\(local.name)」云端进度：完成 \(summary.done) 句")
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
        persist()
        if let user = currentUser {
            phase = user.phase == "listening" && allDone(user) ? .listening : .oral
        }
        if phase == .listening && listenSentences.isEmpty {
            // 切换到听力且题库未加载：懒加载（原版切换用户时会 ensureListening）
            Task { await loadListeningPack() }
        }
        renderSentence()
        showDrawer = false
    }

    private func loadListeningPack() async {
        if let listen = storage.loadSentencePack(name: "listening") {
            listenSentences = listen.sentences
        }
    }

    func deleteCurrentUser() {
        guard let id = state.currentUserId else { return }
        state.users.removeAll { $0.id == id }
        state.currentUserId = state.users.first?.id
        persist()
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
            let completedFirst = user.listenCompleted.keys.filter { user.listenCorrected[$0] == nil }.count
            let corrected = user.listenCorrected.count
            let errors = user.listenErrors.count
            let done = user.listenCompleted.count
            let total = Self.totalListen
            let pct = total + errors > 0 ? Double(completedFirst + corrected) / Double(total + errors) * 100 : 0
            return (errors, done, total, pct)
        }
        let completedFirst = user.completed.keys.filter { user.corrected[$0] == nil }.count
        let corrected = user.corrected.count
        let errors = user.errors.count
        let done = user.completed.count
        let total = Self.totalOral
        let pct = total + errors > 0 ? Double(completedFirst + corrected) / Double(total + errors) * 100 : 0
        return (errors, done, total, pct)
    }

    func allDone(_ user: User) -> Bool {
        user.completed.count >= Self.totalOral
    }

    func allListenDone(_ user: User) -> Bool {
        user.listenCompleted.count >= Self.totalListen
    }

    // MARK: - 选句（口语）

    func renderSentence() {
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
            if let user = currentUser, allDone(user) {
                hintText = "20000 句已全部通过，正在进入听力练习…"
                Task { await enterListeningPhase() }
            } else {
                hintText = "暂无练习句子。"
            }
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
        let sentence = nextListenSentence()
        currentSentence = sentence
        guard let user = currentUser else { return }
        listenMode = user.listenRetellEn ? "en" : "zh"
        guard let sentence else {
            coversOn = false
            hintText = ""
            if allListenDone(user) {
                hintText = "12000 句听力已全部完成。"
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
        user.lastBuiltSession = user.sessionSeq
        user.listenLastBuiltSession = user.listenSessionSeq
        user.listenLastSessionDate = today
    }

    // MARK: - 播放（听力 / 复播）

    func playCurrentAudio(replay: Bool = false) {
        guard let sentence = currentSentence else { return }
        if phase == .listening && !replay { awaitingNext = false }
        isPlaying = true
        Task {
            let result = await TTSService.shared.speak(sentence.en)
            isPlaying = false
            if !result.ok && result.reason == "missing-key" {
                hintText = "语音合成失败：未配置豆包密钥"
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
        guard currentSentence != nil, !isThinking else { return }
        // 先切 UI 状态（引擎已预热，开关是 O(1)），按下即出效果、立即开始采集
        isRecording = true
        clearFeedback()
        showMarking = false
        if !AudioService.shared.startRecording() {
            isRecording = false
            showToast("麦克风不可用，请检查权限")
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        let (samples, rate) = AudioService.shared.stopRecording()
        guard let sentence = currentSentence else { return }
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
        isRecording = true
        clearFeedback()
        if !AudioService.shared.startRecording() {
            isRecording = false
            showToast("麦克风不可用，请检查权限")
        }
    }

    func stopListeningRecording() {
        guard isRecording else { return }
        isRecording = false
        let (samples, rate) = AudioService.shared.stopRecording()
        guard let sentence = currentSentence else { return }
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
            coversOn = false
            correctionText = ""
            altsText = sentence.alts.isEmpty ? "" : "也可以说：\(sentence.alts.joined(separator: "  /  "))"
            hintText = result.comment.isEmpty ? "意思正确" : result.comment
            showMarking = false
            advanceTask?.cancel()
            advanceTask = Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                if !Task.isCancelled { renderSentence() }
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
        // 口语说错：第 1 次只留中文提示；从第 2 次起显示英文原句 + 中文提示
        oralWrongCount += 1
        coversOn = oralWrongCount < 2
        showMarking = false
        correctionText = result.correction
        markedSegments = []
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

    // MARK: - 云同步（仅手动触发）

    func manualSync() {
        guard Keys.hasSupabase else {
            showToast("云同步未配置")
            return
        }
        guard var user = currentUser else {
            showToast("请先添加用户再同步")
            return
        }
        guard NetworkMonitor.shared.isOnline else {
            showToast("未联网，请联网后再手动同步")
            return
        }
        showToast("正在同步「\(user.name)」…")
        Task {
            var restored: Int?
            switch await CloudService.shared.pull(name: user.name) {
            case .found(let remote):
                let before = user.completed.count + user.listenCompleted.count
                user = CloudService.shared.merge(local: user, remote: remote)
                restored = max(0, user.completed.count + user.listenCompleted.count - before)
            case .failed:
                showToast("同步失败：无法读取云端进度，请检查网络后重试")
                return
            case .absent:
                break
            }
            replaceUser(user)

            let newPhase: Phase = user.phase == "listening" ? .listening : .oral
            if newPhase != phase {
                phase = newPhase
                if phase == .listening { await reloadListeningPack() }
            }
            persist()
            renderSentence()

            let pushed = await CloudService.shared.push(user: user)
            CloudService.shared.flushLogs()

            let summary = stats(user)
            if !pushed {
                showToast("同步失败，请检查网络后重试")
            } else if let restored, restored > 0 {
                showToast("已合并云端进度，新增 \(restored) 句，当前完成 \(summary.done) 句")
            } else {
                showToast("「\(user.name)」同步完成，当前完成 \(summary.done) 句")
            }
        }
    }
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
