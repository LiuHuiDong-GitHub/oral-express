//  AppModel+Features.swift
//  阶段切换、下载 Markdown、云同步状态文字。
//  与 src/app.js 的 enterListeningPhase / buildMarkdown / updateCloudStatus 对齐。

import Foundation
#if canImport(UIKit)
import UIKit
#endif

extension AppModel {

    // MARK: - 云同步状态（等价 updateCloudStatus + deviceInfo）

    var cloudStatusText: String {
        guard Keys.hasSupabase else { return "云同步(未配置)" }
        return "云同步(已同步)"
    }

    private static var deviceLabel: String {
#if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
#else
        return "本机"
#endif
    }

    // MARK: - 进入听力阶段

    func enterListeningPhase() async {
        guard var user = currentUser else { return }
        loadingText = "正在准备 12000 句听力练习…"
        await reloadListeningPack()
        user.phase = "listening"
        replaceUser(user)
        persist()
        phase = .listening
        showPhaseModal = false
        showDrawer = false
        renderListenSentence()
        loadingText = nil
        CloudService.shared.flushLogs()
    }

    func reloadListeningPack() async {
        // 懒加载：已就绪则直接复用；首次进入听力阶段才解析 12000 句，且放后台线程
        guard listenSentences.isEmpty else { return }
        let pack = await Task.detached(priority: .userInitiated) {
            AppStorage.shared.loadSentencePackFast(name: "listening")
        }.value
        if let pack {
            listenSentences = pack.sentences
        }
    }

    /// 调试用「下一阶段」：在口语阶段和听力阶段之间来回切换（不要求口语 100% 通过）。
    func togglePhase() {
        showDrawer = false
        if phase == .listening {
            phase = .oral
            updateUser { $0.phase = "oral" }
            persist()
            renderSentence()
            showToast("已切回口语练习阶段")
        } else {
            Task {
                await enterListeningPhase()
                showToast("已切换到听力练习阶段")
            }
        }
    }

    // MARK: - 下载 Markdown（等价 buildMarkdown + api.exportMd）

    func exportMarkdown() {
        let content = buildMarkdown()
        let name = phase == .listening
            ? "\(currentUser?.name ?? "口语直通车")-听力12000句.md"
            : "\(currentUser?.name ?? "口语直通车")-20000句.md"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            presentShare(url)
        } catch {
            showToast("导出失败：\(error.localizedDescription)")
        }
    }

    func buildMarkdown() -> String {
        let listening = phase == .listening
        let bank = listening ? listenSentences : sentences
        let total = listening ? AppModel.totalListen : AppModel.totalOral
        let title = currentUser?.name ?? "口语直通车"

        var lines: [String] = ["【学习效果】"]
        if listening {
            lines.append("听力练习：持续 8h 高强度练习，2天可以完成；")
            lines.append("保持每天认真听并复述，普通强度，3～4天可以完成；")
            lines.append(Self.stripChineseEnding("每天完成3000句，1周可以完成 12000 句听力。"))
        } else {
            lines.append("口语练习：持续10h高强度练习，2天可以完成；")
            lines.append("保持每天持续练，普通强度，3天可以完成；")
            lines.append(Self.stripChineseEnding("每天完成4000句，1周可以完成。"))
        }
        lines.append("")
        lines.append("# \(title) · \(listening ? "听力" : "口语") \(total) 句")
        lines.append("")

        for sentence in bank {
            if listening {
                lines.append("\(sentence.id). \(sentence.en)")
                lines.append(Self.stripChineseEnding(sentence.zh))
                if let err = latestListenError(id: sentence.id), !err.spoken.isEmpty {
                    let compactSpoken = Self.compact(err.spoken)
                    if compactSpoken != Self.compact(sentence.zh) && compactSpoken != Self.compact(sentence.en) {
                        let label = err.mode == "zh" ? "错误中文翻译" : "错误英文复述"
                        lines.append(Self.stripChineseEnding("（\(label)）\(err.spoken)"))
                    }
                }
            } else {
                lines.append("\(sentence.id). \(Self.stripChineseEnding(sentence.zh))")
                lines.append(sentence.en)
                if let text = latestOralError(id: sentence.id), !text.isEmpty {
                    lines.append(Self.stripChineseEnding("（最近一次错误）\(text)"))
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// 导出 Markdown 时去掉中文句末尾的句号（英文句点保留）
    static func stripChineseEnding(_ text: String) -> String {
        var out = text
        while out.hasSuffix("。") {
            out.removeLast()
        }
        return out
    }

    // MARK: - 最近一次错误（等价 latestOralError / latestListenError）

    private func latestOralError(id: Int) -> String? {
        guard let user = currentUser else { return nil }
        if let current = user.errors[id] {
            let fromCurrent = current.lastSpoken.isEmpty ? current.markedText : current.lastSpoken
            if !fromCurrent.isEmpty { return fromCurrent }
        }
        return user.lastErrors[id]
    }

    private func latestListenError(id: Int) -> (spoken: String, mode: String, at: Double)? {
        guard let user = currentUser else { return nil }
        let current = Self.normalizeListenError(rec: user.listenErrors[id])
        let last = Self.normalizeListenError(last: user.listenLastErrors[id])
        switch (current, last) {
        case let (c?, l?): return c.at >= l.at ? c : l
        case let (c?, nil): return c
        case let (nil, l?): return l
        default: return nil
        }
    }

    private static func normalizeListenError(rec: ErrorRecord?) -> (spoken: String, mode: String, at: Double)? {
        guard let rec else { return nil }
        let raw = rec.lastSpoken.isEmpty ? rec.markedText : rec.lastSpoken
        let spoken = stripTags(raw)
        guard !spoken.isEmpty else { return nil }
        let mode = rec.mode ?? (Evaluator.isLikelyChineseText(spoken) ? "zh" : "en")
        return (spoken, mode, rec.at)
    }

    private static func normalizeListenError(last: ListenLastError?) -> (spoken: String, mode: String, at: Double)? {
        guard let last else { return nil }
        let spoken = stripTags(last.spoken)
        guard !spoken.isEmpty else { return nil }
        let mode = last.mode.isEmpty ? (Evaluator.isLikelyChineseText(spoken) ? "zh" : "en") : last.mode
        return (spoken, mode, last.at)
    }

    private static func stripTags(_ text: String) -> String {
        var result = ""
        var inside = false
        for char in text {
            if char == "<" { inside = true; continue }
            if char == ">" { inside = false; continue }
            if !inside { result.append(char) }
        }
        return result
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compact(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    // MARK: - 分享

    private func presentShare(_ url: URL) {
#if canImport(UIKit)
        guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
            showToast("无法打开分享面板")
            return
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = root.view
            popover.sourceRect = CGRect(x: root.view.bounds.midX,
                                       y: root.view.bounds.maxY - 140,
                                       width: 1,
                                       height: 1)
        }
        root.present(activity, animated: true)
#endif
    }
}
