//  ReviewEngine.swift
//  错句调度内核（纯函数，无副作用），与 src/app.js + src/core/scheduling.js 规则完全等价。
//
//  规则（口语 / 听力共用）：
//  1. repeatsLeft <= 0：额度用完，不再出现
//  2. 未通过过一次（initialPassed=false 且 doneCount=0）：属于当场练习未完成，随时续上
//  3. 当场通过后：距离出错时间超过 24 小时，才在下一次进入时出现第 1 次复习
//  4. doneCount >= 1（第 1 次复习完成）：不再出现在常规队列，第 2 次由阶段最终复习统一处理

import Foundation

enum ReviewEngine {

    static let oneDayMillis: Double = 24 * 60 * 60 * 1000

    /// 当场练习被打断、从未通过过：随时续上（含当天重开）。
    static func isUnfinished(_ rec: ErrorRecord?) -> Bool {
        guard let rec else { return false }
        return !rec.initialPassed && rec.doneCount == 0
    }

    /// 判断某条错句记录在本次会话是否"到点该出现"。
    static func dueThisSession(_ rec: ErrorRecord?,
                               sessionSeq: Int,
                               now: Double = DateHelper.nowMillis()) -> Bool {
        guard let rec else { return false }
        if rec.repeatsLeft <= 0 { return false }
        if isUnfinished(rec) { return true }
        if rec.doneCount >= 1 { return false }
        let errorAt = rec.errorAt > 0 ? rec.errorAt : rec.at
        if errorAt <= 0 { return true }
        return now - errorAt >= oneDayMillis
    }

    /// 构建本会话的复习队列：到点的错句（按 id 升序）+ 次日遗留队列（去重）。
    static func buildReviewQueue(errors: IntKeyed<ErrorRecord>,
                                 tomorrowReview: [Int],
                                 sessionSeq: Int,
                                 now: Double = DateHelper.nowMillis()) -> [Int] {
        var entries: [(id: Int, priority: Int)] = []
        for (id, rec) in errors {
            guard dueThisSession(rec, sessionSeq: sessionSeq, now: now) else { continue }
            entries.append((id: id, priority: isUnfinished(rec) ? 0 : 1))
        }
        entries.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.id < rhs.id
        }

        var seen = Set<Int>()
        var result: [Int] = []
        for id in entries.map({ $0.id }) + tomorrowReview where id > 0 && seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// 最终复习阶段仍未练过的错句 id（按 id 升序）。
    static func pendingFinalReview(errors: IntKeyed<ErrorRecord>,
                                   lastErrors: IntKeyed<String>,
                                   finalReviewDone: IntKeyed<Bool>) -> [Int] {
        let allIds = Set(errors.keys).union(lastErrors.keys)
        return allIds.filter { finalReviewDone[$0] != true }.sorted()
    }
}
