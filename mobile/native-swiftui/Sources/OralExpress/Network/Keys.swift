//  Keys.swift
//  云端 Key 的读取入口。
//  构建脚本 build-native-swiftui.js 会用 config.local.json 生成 Keys.generated.swift；
//  若尚未生成，App 会提示未配置 Key，而不是崩溃。

import Foundation

enum Keys {
    // 由 Keys.generated.swift 提供默认值；未生成时为空字符串。
    static var doubao: String {
        GeneratedKeys.doubao
    }

    static var deepseek: String {
        GeneratedKeys.deepseek
    }

    static var deepseekBase: String {
        GeneratedKeys.deepseekBase.isEmpty ? "https://api.deepseek.com" : GeneratedKeys.deepseekBase
    }

    static var deepseekModel: String {
        GeneratedKeys.deepseekModel.isEmpty ? "deepseek-flash" : GeneratedKeys.deepseekModel
    }

    static var supabaseURL: String { GeneratedKeys.supabaseURL }
    static var supabaseAnonKey: String { GeneratedKeys.supabaseAnonKey }

    static var hasDoubao: Bool { !doubao.isEmpty }
    static var hasDeepseek: Bool { !deepseek.isEmpty }
    static var hasSupabase: Bool { !supabaseURL.isEmpty && !supabaseAnonKey.isEmpty }
}
