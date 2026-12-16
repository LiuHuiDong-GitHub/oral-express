//  Evaluator.swift
//  src/evaluate.js 的 Swift 移植：本地判题与标红。
//  行为必须与网页端一致——离线时它就是唯一判据，在线时它给云端结果做 grounded 守卫。

import Foundation

/// 标红片段：UI 层据此渲染彩色文字，markedText 则与网页版 markPlain 完全一致。
struct MarkedSegment: Hashable {
    enum Kind: Hashable { case ok, bad, arrow, fix, miss, extra }
    var text: String
    var kind: Kind
}

enum Evaluator {

    // MARK: - 词表

    private static let stopwords: Set<String> = [
        "a", "an", "the", "to", "of", "in", "on", "at", "for", "from", "with", "by",
        "and", "or", "but", "so", "if", "that", "this", "these", "those", "it", "its",
        "is", "am", "are", "was", "were", "be", "been", "being", "do", "does", "did",
        "have", "has", "had", "will", "would", "can", "could", "should", "may", "might",
        "must", "i", "you", "he", "she", "we", "they", "me", "him", "her", "us", "them",
        "my", "your", "his", "our", "their", "not", "too", "very", "just", "about",
        "into", "over", "after", "before", "than", "then", "there", "here", "as"
    ]

    private static let contractions: [String: String] = [
        "i'm": "i am", "you're": "you are", "he's": "he is", "she's": "she is",
        "it's": "it is", "we're": "we are", "they're": "they are",
        "i've": "i have", "you've": "you have", "we've": "we have", "they've": "they have",
        "i'll": "i will", "you'll": "you will", "he'll": "he will", "she'll": "she will",
        "we'll": "we will", "they'll": "they will",
        "i'd": "i would", "you'd": "you would", "he'd": "he would", "she'd": "she would",
        "we'd": "we would", "they'd": "they would",
        "isn't": "is not", "aren't": "are not", "wasn't": "was not", "weren't": "were not",
        "don't": "do not", "doesn't": "does not", "didn't": "did not",
        "haven't": "have not", "hasn't": "has not", "hadn't": "had not",
        "won't": "will not", "wouldn't": "would not", "can't": "cannot",
        "couldn't": "could not", "shouldn't": "should not", "mustn't": "must not",
        "let's": "let us", "that's": "that is", "what's": "what is", "there's": "there is"
    ]

    private static let synonyms: [String: String] = [
        "like": "like", "love": "like", "enjoy": "like", "prefer": "like",
        "finish": "finish", "complete": "finish",
        "start": "start", "begin": "start",
        "big": "big", "large": "big", "huge": "big",
        "small": "small", "little": "small",
        "good": "good", "nice": "good", "great": "good", "fine": "good",
        "bad": "bad", "poor": "bad",
        "fast": "fast", "quick": "fast", "rapidly": "fast", "quickly": "fast",
        "buy": "buy", "purchase": "buy",
        "get": "get", "obtain": "get", "receive": "get",
        "help": "help", "assist": "help",
        "need": "need", "require": "need",
        "want": "want",
        "think": "think", "believe": "think",
        "make": "make", "create": "make",
        "use": "use", "utilize": "use",
        "problem": "problem", "issue": "problem",
        "because": "because", "since": "because",
        "although": "although", "though": "although",
        "hard": "hard", "difficult": "hard",
        "say": "say", "speak": "say", "tell": "say",
        "improve": "improve", "better": "improve",
        "check": "check", "examine": "check",
        "fix": "fix", "repair": "fix", "debug": "fix",
        "student": "student", "students": "student"
    ]

    private static let zhParticles: Set<Character> = ["的", "了", "着", "过", "吗", "呢", "吧", "啊", "呀", "嘛", "么", "得", "地"]

    private static let antonyms: [(String, String)] = [
        ("昨天", "明天"), ("今天", "昨天"), ("今天", "明天"),
        ("借", "还"), ("买", "卖"), ("来", "去"), ("关", "开"), ("对", "错"), ("真", "假")
    ]

    // MARK: - 英文归一

    private static let contractionPattern = try! NSRegularExpression(pattern: "[a-z]+'[a-z]+")
    private static let nonWordPattern = try! NSRegularExpression(pattern: "[^a-z0-9\\s']")
    private static let spacePattern = try! NSRegularExpression(pattern: "\\s+")

    private static func expandContractions(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let matches = contractionPattern.matches(in: text, range: range)
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for match in matches {
            guard let r = Range(match.range, in: text) else { continue }
            result += text[cursor..<r.lowerBound]
            let word = String(text[r])
            result += contractions[word] ?? word
            cursor = r.upperBound
        }
        result += text[cursor...]
        return result
    }

    static func normalizeEnglish(_ text: String) -> String {
        var s = text.lowercased()
        s = expandContractions(s)
        s = nonWordPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        s = spacePattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tokenize(_ text: String) -> [String] {
        normalizeEnglish(text).split(separator: " ").map(String.init)
    }

    // MARK: - 语种判断

    private static func countMatches(_ text: String, pattern: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func chineseCharCount(_ text: String) -> Int {
        countMatches(text, pattern: "[\\u4e00-\\u9fff]")
    }

    private static func latinCharCount(_ text: String) -> Int {
        countMatches(text, pattern: "[a-zA-Z]")
    }

    static func isMostlyChinese(_ text: String) -> Bool {
        let cn = chineseCharCount(text)
        let en = latinCharCount(text)
        if cn >= 2 && cn >= en { return true }
        return cn >= 4 && Double(cn) > Double(en) * 1.2
    }

    static func isChineseUtterance(_ text: String, zh: String) -> Bool {
        let str = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if str.isEmpty { return false }
        if isMostlyChinese(str) { return true }
        let spokenCn = Array(str.filter { isChinese($0) })
        let promptCn = Array(zh.filter { isChinese($0) })
        if spokenCn.count >= 2 { return true }
        if promptCn.count >= 4 && spokenCn.count >= 3 {
            let set = Set(spokenCn)
            let hit = promptCn.filter { set.contains($0) }.count
            if hit >= 3 && Double(hit) / Double(promptCn.count) >= 0.45 { return true }
        }
        return false
    }

    static func isMostlyEnglish(_ text: String) -> Bool {
        let cn = chineseCharCount(text)
        let en = latinCharCount(text)
        return en >= 6 && en > cn * 2
    }

    /// 用于兼容老数据里只有字符串的听力错误记录。
    static func isLikelyChineseText(_ text: String) -> Bool {
        chineseCharCount(text) > latinCharCount(text)
    }

    static func isChinese(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
    }

    // MARK: - 对齐

    private static func canon(_ token: String) -> String {
        synonyms[token] ?? token
    }

    private static func contentTokens(_ tokens: [String]) -> [String] {
        tokens.map(canon).filter { !stopwords.contains($0) && $0.count > 1 }
    }

    private static func levenshtein(_ a: [String], _ b: [String]) -> [[Int]] {
        let n = a.count
        let m = b.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = a[i - 1] == b[j - 1] ? 0 : 1
                    dp[i][j] = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                }
            }
        }
        return dp
    }

    private struct Op {
        enum Kind { case ok, sub, del, ins }
        var kind: Kind
        var user: String
        var target: String
    }

    private static func alignWords(_ userTokens: [String], _ targetTokens: [String]) -> [Op] {
        let dp = levenshtein(userTokens, targetTokens)
        var i = userTokens.count
        var j = targetTokens.count
        var ops: [Op] = []
        while i > 0 || j > 0 {
            if i > 0, j > 0, dp[i][j] == dp[i - 1][j - 1], userTokens[i - 1] == targetTokens[j - 1] {
                ops.append(Op(kind: .ok, user: userTokens[i - 1], target: targetTokens[j - 1]))
                i -= 1; j -= 1
            } else if i > 0, j > 0, dp[i][j] == dp[i - 1][j - 1] + 1 {
                ops.append(Op(kind: .sub, user: userTokens[i - 1], target: targetTokens[j - 1]))
                i -= 1; j -= 1
            } else if j > 0, dp[i][j] == dp[i][j - 1] + 1 {
                ops.append(Op(kind: .del, user: "", target: targetTokens[j - 1]))
                j -= 1
            } else if i > 0, dp[i][j] == dp[i - 1][j] + 1 {
                ops.append(Op(kind: .ins, user: userTokens[i - 1], target: ""))
                i -= 1
            } else if i > 0, j > 0 {
                ops.append(Op(kind: .sub, user: userTokens[i - 1], target: targetTokens[j - 1]))
                i -= 1; j -= 1
            } else if j > 0 {
                ops.append(Op(kind: .del, user: "", target: targetTokens[j - 1]))
                j -= 1
            } else {
                ops.append(Op(kind: .ins, user: userTokens[i - 1], target: ""))
                i -= 1
            }
        }
        return ops.reversed()
    }

    private static func similarity(_ a: [String], _ b: [String]) -> Double {
        if a.isEmpty && b.isEmpty { return 1 }
        let dp = levenshtein(a, b)
        let dist = Double(dp[a.count][b.count])
        return 1 - dist / Double(max(a.count, b.count, 1))
    }

    private static func coverage(_ userContent: [String], _ targetContent: [String]) -> Double {
        if targetContent.isEmpty { return 1 }
        let set = Set(userContent)
        let hit = targetContent.filter { set.contains($0) }.count
        return Double(hit) / Double(targetContent.count)
    }

    private static func markSegments(_ ops: [Op]) -> [MarkedSegment] {
        var result: [MarkedSegment] = []
        for op in ops {
            switch op.kind {
            case .ok:
                result.append(MarkedSegment(text: op.user, kind: .ok))
            case .sub:
                result.append(MarkedSegment(text: op.user, kind: .bad))
                result.append(MarkedSegment(text: "→", kind: .arrow))
                result.append(MarkedSegment(text: op.target, kind: .fix))
            case .del:
                result.append(MarkedSegment(text: "+\(op.target)", kind: .miss))
            case .ins:
                result.append(MarkedSegment(text: "−\(op.user)", kind: .extra))
            }
        }
        return result
    }

    /// 与网页版 markPlain 输出一致（用于持久化 / 云端 / 导出）。
    private static func markPlain(_ ops: [Op]) -> String {
        ops.map { op -> String in
            switch op.kind {
            case .ok: return op.user
            case .sub: return "\(op.user)→\(op.target)"
            case .del: return "+\(op.target)"
            case .ins: return "−\(op.user)"
            }
        }.joined(separator: " ")
    }

    // MARK: - 口语判定

    static func evaluateUtterance(_ spoken: String, sentence: Sentence) -> EvaluateResult {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return EvaluateResult(empty: true)
        }
        if isChineseUtterance(raw, zh: sentence.zh) {
            return EvaluateResult(empty: false, chinese: true, correct: false)
        }

        let candidates = [sentence.en] + sentence.alts
        let userTokens = tokenize(raw)
        let userContent = contentTokens(userTokens)

        var bestCandidate = sentence.en
        var bestSim = 0.0
        var bestCov = 0.0
        var bestScore = -1.0

        for candidate in candidates {
            let targetTokens = tokenize(candidate)
            let targetContent = contentTokens(targetTokens)
            let sim = similarity(userTokens, targetTokens)
            let cov = coverage(userContent, targetContent)
            let score = sim * 0.62 + cov * 0.38
            if score > bestScore {
                bestCandidate = candidate
                bestSim = sim
                bestCov = cov
                bestScore = score
            }
        }
        _ = bestCandidate

        let meaningOK = bestScore >= 0.82 || (bestCov >= 0.78 && bestSim >= 0.58)
        let ops = alignWords(userTokens, tokenize(sentence.en))
        let errorOps = ops.filter { $0.kind != .ok }

        var result = EvaluateResult()
        result.empty = false
        result.chinese = false
        result.correct = meaningOK
        result.score = max(0, bestScore)
        result.markedText = markPlain(ops)
        result.correction = sentence.en
        result.alts = Array(sentence.alts.prefix(2))
        result.errorCount = errorOps.count
        return result
    }

    /// 带标红片段的版本，UI 渲染用。
    static func markedSegments(spoken: String, sentence: Sentence) -> [MarkedSegment] {
        let ops = alignWords(tokenize(spoken), tokenize(sentence.en))
        return markSegments(ops)
    }

    // MARK: - 中文语义判定

    private static func zhContent(_ s: String) -> String {
        String(s.filter { isChinese($0) && !zhParticles.contains($0) })
    }

    private static func zhChunks(_ zh: String) -> [String] {
        let separators = CharacterSet(charactersIn: "，。？！、；：,.!?;:")
            .union(.whitespacesAndNewlines)
        return zh.components(separatedBy: separators)
            .map { String($0.filter { isChinese($0) }) }
            .filter { $0.count >= 2 }
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        var out = Set<String>()
        guard chars.count >= 2 else { return out }
        for i in 0..<(chars.count - 1) {
            out.insert(String(chars[i...i + 1]))
        }
        return out
    }

    static func evaluateChineseMeaning(_ spoken: String, zh: String) -> EvaluateResult {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return EvaluateResult(empty: true)
        }
        if isMostlyEnglish(raw) {
            return EvaluateResult(empty: false, english: true, correct: false,
                                  markedText: raw, correction: zh)
        }

        let a = zhContent(raw)
        let b = zhContent(zh)
        if a.count < 2 || b.count < 2 {
            return EvaluateResult(empty: false, english: false, correct: false,
                                  contentChars: a.count, markedText: raw, correction: zh)
        }

        let setB = Set(b)
        let hit = a.filter { setB.contains($0) }.count
        let cov = Double(hit) / Double(b.count)
        let prec = Double(hit) / Double(a.count)

        let bigA = bigrams(a)
        let bigB = bigrams(b)
        let bigHit = bigA.filter { bigB.contains($0) }.count
        let bigRecall = bigB.isEmpty ? 0 : Double(bigHit) / Double(bigB.count)
        let bigPrec = bigA.isEmpty ? 0 : Double(bigHit) / Double(bigA.count)

        let keys = zhChunks(zh)
        let aContent = zhContent(a)
        let keyHit = keys.isEmpty ? 1.0 : Double(keys.filter { raw.contains($0) || aContent.contains(zhContent($0)) }.count) / Double(keys.count)

        let hasAntonymConfusion = antonyms.contains { x, y in
            let targetX = b.contains(x) && !b.contains(y)
            let targetY = b.contains(y) && !b.contains(x)
            let saidX = a.contains(x) && !a.contains(y)
            let saidY = a.contains(y) && !a.contains(x)
            return (targetX && saidY) || (targetY && saidX)
        }

        let minLen = max(3, Int(ceil(Double(b.count) * 0.6)))
        let enoughLen = a.count >= minLen

        let score = cov * 0.24 + prec * 0.16 + bigRecall * 0.36 + bigPrec * 0.24
        let correct = enoughLen && !hasAntonymConfusion && score >= 0.55 && bigRecall >= 0.4

        let missing = Array(keys.filter { !raw.contains($0) && !aContent.contains(zhContent($0)) }.prefix(5))

        var result = EvaluateResult()
        result.empty = false
        result.english = false
        result.chinese = false
        result.correct = correct
        result.score = score
        result.contentChars = a.count
        result.correction = zh
        result.alts = []
        result.errorCount = correct ? 0 : max(1, missing.count)
        if correct {
            result.markedText = raw
        } else {
            let suffix = missing.isEmpty ? "" : "  +" + missing.joined(separator: " +")
            result.markedText = raw + suffix
        }
        return result
    }
}
