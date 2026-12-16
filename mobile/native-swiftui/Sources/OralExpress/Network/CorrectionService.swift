//  CorrectionService.swift
//  DeepSeek 纠音 / 语义判定，prompt 与 src/evaluate.js 及 src/app.js 保持一致。
//  返回 EvaluateResult；口语 / 听力 En / 听力 Zh 统一走 evaluate.js 的融合逻辑。

import Foundation

final class CorrectionService {

    static let shared = CorrectionService()

    // MARK: - 口语复述判定（src/app.js applyResult 融合逻辑）

    func judgeOral(spoken: String, sentence: Sentence) async -> EvaluateResult {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keys.hasDeepseek else {
            return localOral(spoken: raw, sentence: sentence)
        }

        let local = Evaluator.evaluateUtterance(raw, sentence: sentence)
        if local.chinese || local.empty {
            return local
        }

        guard let remote = await requestOral(spoken: raw, sentence: sentence) else {
            return local
        }

        let spokeChinese = (remote["spoke_chinese"] as? Bool) ?? false
        if spokeChinese {
            return EvaluateResult(
                empty: false, chinese: true, correct: false,
                markedText: raw, correction: sentence.en,
                comment: remote["comment"] as? String ?? "请说英文"
            )
        }

        let heard = String(remote["heard"] as? String ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let heardLocal = Evaluator.evaluateUtterance(heard, sentence: sentence)

        let rawScore = local.score
        let heardScore = heardLocal.score
        let copiedAnswer = heardScore >= 0.85 && rawScore < 0.5
        let finalSpoken = copiedAnswer || heard.isEmpty ? raw : heard
        let marked = copiedAnswer ? local : heardLocal
        let grounded = rawScore >= 0.45
        let meaningOk = (remote["meaning_ok"] as? Bool) ?? false

        var result = EvaluateResult()
        result.empty = false
        result.chinese = false
        result.spoken = finalSpoken
        result.correct = local.correct || (meaningOk && grounded && !copiedAnswer)
        result.score = max(rawScore, marked.score)
        result.markedText = marked.markedText
        result.correction = String(remote["correction"] as? String ?? sentence.en)
        result.alts = ((remote["alts"] as? [String]) ?? sentence.alts).prefix(2).map { $0 }
        result.errorCount = result.correct ? 0 : max(1, marked.errorCount)
        result.comment = String(remote["comment"] as? String ?? "")
        return result
    }

    // MARK: - 听力英文复述（src/app.js finishListenSpoken En 分支融合逻辑）

    func judgeListenEn(spoken: String, sentence: Sentence) async -> EvaluateResult {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keys.hasDeepseek else {
            return localOral(spoken: raw, sentence: sentence)
        }

        let local = Evaluator.evaluateUtterance(raw, sentence: sentence)
        if local.chinese || local.empty {
            return local
        }

        guard let remote = await requestOral(spoken: raw, sentence: sentence) else {
            return local
        }

        let spokeChinese = (remote["spoke_chinese"] as? Bool) ?? false
        if spokeChinese {
            return EvaluateResult(
                empty: false, chinese: true, correct: false,
                markedText: raw, correction: sentence.en,
                comment: remote["comment"] as? String ?? "请说英文"
            )
        }

        let heard = String(remote["heard"] as? String ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let heardLocal = Evaluator.evaluateUtterance(heard, sentence: sentence)

        let rawScore = local.score
        let heardScore = heardLocal.score
        let copiedAnswer = heardScore >= 0.85 && rawScore < 0.5
        let finalSpoken = copiedAnswer || heard.isEmpty ? raw : heard
        let marked = copiedAnswer ? local : heardLocal
        let grounded = rawScore >= 0.45
        let meaningOk = (remote["meaning_ok"] as? Bool) ?? false

        var result = EvaluateResult()
        result.empty = false
        result.chinese = false
        result.spoken = finalSpoken
        result.correct = local.correct || (meaningOk && grounded && !copiedAnswer)
        result.score = max(rawScore, marked.score)
        result.markedText = marked.markedText
        result.correction = String(remote["correction"] as? String ?? sentence.en)
        result.alts = ((remote["alts"] as? [String]) ?? sentence.alts).prefix(2).map { $0 }
        result.errorCount = result.correct ? 0 : max(1, marked.errorCount)
        result.comment = String(remote["comment"] as? String ?? "")
        return result
    }

    // MARK: - 听力中文语义判定（src/app.js finishListenSpoken Zh 分支）

    func judgeListenZh(spoken: String, sentence: Sentence) async -> EvaluateResult {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keys.hasDeepseek else {
            return localZh(spoken: raw, zh: sentence.zh)
        }

        let local = Evaluator.evaluateChineseMeaning(raw, zh: sentence.zh)
        if local.english {
            return EvaluateResult(
                empty: false, english: true, correct: false,
                markedText: raw, correction: sentence.zh,
                comment: "当前句请用中文复述"
            )
        }

        guard let remote = await requestZh(spoken: raw, sentence: sentence) else {
            return local
        }

        let spokeEnglish = (remote["spoke_english"] as? Bool) ?? false
        if spokeEnglish {
            return EvaluateResult(
                empty: false, english: true, correct: false,
                markedText: raw, correction: sentence.zh,
                comment: remote["comment"] as? String ?? "当前句请用中文复述"
            )
        }

        let heard = String(remote["heard"] as? String ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let heardLocal = Evaluator.evaluateChineseMeaning(heard, zh: sentence.zh)

        let meaningOk = (remote["meaning_ok"] as? Bool) ?? false
        let zhChars = heard.filter { Evaluator.isChinese($0) }.count
        let targetZhChars = sentence.zh.filter { Evaluator.isChinese($0) }.count
        let minLen = max(3, Int(ceil(Double(targetZhChars) * 0.5)))
        let pass = meaningOk && zhChars >= minLen

        var result = EvaluateResult()
        result.empty = false
        result.english = false
        result.chinese = false
        result.correct = pass
        result.spoken = heard.isEmpty ? raw : heard
        result.score = heardLocal.score
        result.contentChars = zhChars
        result.markedText = pass ? heard : heardLocal.markedText
        result.correction = String(remote["correction"] as? String ?? sentence.zh)
        result.alts = []
        result.errorCount = pass ? 0 : max(1, heardLocal.errorCount)
        result.comment = String(remote["comment"] as? String ?? "")
        return result
    }

    // MARK: - 本地兜底

    private static let evaluatorLock = NSLock()

    private func localOral(spoken: String, sentence: Sentence) -> EvaluateResult {
        Evaluator.evaluateUtterance(spoken, sentence: sentence)
    }

    private func localZh(spoken: String, zh: String) -> EvaluateResult {
        Evaluator.evaluateChineseMeaning(spoken, zh: zh)
    }

    // MARK: - 网络请求

    private func requestOral(spoken: String, sentence: Sentence) async -> [String: Any]? {
        return await CorrectionRequestor.request(
            task: "oral",
            spoken: spoken,
            sentence: sentence
        )
    }

    private func requestZh(spoken: String, sentence: Sentence) async -> [String: Any]? {
        return await CorrectionRequestor.request(
            task: "listen-zh",
            spoken: spoken,
            sentence: sentence
        )
    }
}

// MARK: - 请求执行器

private enum CorrectionRequestor {

    private static var base: String {
        Keys.deepseekBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func request(task: String, spoken: String, sentence: Sentence) async -> [String: Any]? {
        guard !Keys.deepseek.isEmpty, let url = URL(string: base + "/chat/completions") else { return nil }

        let system = CorrectionService.systemPrompt(task: task)
        let user = CorrectionService.userPrompt(task: task, spoken: spoken, sentence: sentence)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 16
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(Keys.deepseek)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": Keys.deepseekModel,
            "thinking": ["type": "disabled"],
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data

        guard let (respData, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        guard let root = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { return nil }
        return CorrectionService.parseJSON(content)
    }
}

// MARK: - prompt 与 JSON 解析（与 oral-direct.js 一致）

private extension CorrectionService {

    static func systemPrompt(task: String) -> String {
        if task == "listen-zh" {
            return """
            你为中国大学生 CET-4 听力复述服务。学生会先听到一句英文，再用中文说出这句话的意思。请把「学生中文复述」与「参考中文翻译」做对比，判断两者意思是否一致（措辞不同、说法不同都不影响，只要核心意思相同就算通过）。只输出 JSON：{"spoke_english":boolean,"heard":string,"meaning_ok":boolean,"correction":string,"comment":string}。判断规则：1) 学生明显在说英文或拼音：spoke_english=true，meaning_ok=false。2) 学生中文与原翻译意思一致（可用完全不同的措辞）：meaning_ok=true。3) 学生中文有明显语法错误，或意思与原翻译不符（说反、漏掉关键信息、答非所问、张冠李戴）：meaning_ok=false。heard 把学生复述整理成通顺的中文。correction 给出一句正确的中文参考翻译。不通过时 comment 用一句中文指出具体问题（不超过 20 字）；通过时 comment 写「意思正确」。
            """
        }
        return """
        你为中国大学生 CET-4 口语训练服务。用户是中国人，英语发音不标准、连读不清是常态。系统语音识别常按单词发音硬切，会把一句完整英文听成破碎、奇怪的单词。你必须先判断学生有没有在说英文，再做听写还原和对错判断。只输出 JSON：{"spoke_chinese":boolean,"heard":string,"meaning_ok":boolean,"correction":string,"alts":[string,string],"comment":string} 若识别结果是中文、拼音，或学生明显在朗读题干中文：spoke_chinese=true，heard 留空，meaning_ok=false。这不是翻译题，说中文一律不算通过。heard 只能根据识别结果还原学生说的英文，只修口音/听写误差，必须保留语法、时态、用词、漏词等真实错误。严禁根据中文题意或参考译文把 heard 改写成标准答案。meaning_ok 只在学生确实说了英文、且意思与中文目标一致时为 true。correction 才是语法正确的英文。alts 给 1 到 2 种其它正确说法。comment 用一句中文说明，不超过 20 字。
        """
    }

    static func userPrompt(task: String, spoken: String, sentence: Sentence) -> String {
        if task == "listen-zh" {
            return [
                "英文原句：\(sentence.en)",
                "参考中文：\(sentence.zh)",
                "学生复述：\(spoken.isEmpty ? "（空）" : spoken)"
            ].joined(separator: "\n")
        }
        return [
            "中文目标：\(sentence.zh)",
            "参考译文：\(sentence.en)",
            "其它参考：\(sentence.alts.joined(separator: " / "))",
            "语音识别结果：\(spoken.isEmpty ? "（空）" : spoken)"
        ].joined(separator: "\n")
    }

    static func parseJSON(_ text: String) -> [String: Any]? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = raw.range(of: "```") {
            raw = String(raw[range.upperBound...])
            if let end = raw.range(of: "```") {
                raw = String(raw[..<end.lowerBound])
            }
        }
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}") else { return nil }
        let body = String(raw[start...end])
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
    }

    static func isChinese(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
    }
}
