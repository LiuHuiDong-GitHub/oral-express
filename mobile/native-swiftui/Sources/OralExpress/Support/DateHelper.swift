//  DateHelper.swift
//  本地日期字符串工具，与 app.js 的 todayStr / tomorrowStr 行为一致。

import Foundation

enum DateHelper {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func todayString(_ date: Date = Date()) -> String {
        formatter.string(from: date)
    }

    static func tomorrowString(_ date: Date = Date()) -> String {
        let d = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date
        return formatter.string(from: d)
    }

    static func nowMillis() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    /// 把 "2026-01-02" 转成当天本地 0 点的毫秒（用于老数据 errorDate 回退）。
    static func millis(fromDayString dayString: String) -> Double {
        let parts = dayString.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let y = parts[0], let m = parts[1], let d = parts[2] else { return 0 }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        guard let date = Calendar.current.date(from: comps) else { return 0 }
        return date.timeIntervalSince1970 * 1000
    }
}
