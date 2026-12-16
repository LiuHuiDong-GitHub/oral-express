//  OralExpressApp.swift
//  原生 SwiftUI App 入口（iPhone / iPad 通用）。

import SwiftUI

@main
struct OralExpressApp: App {
    // 单例模型：保证启动阶段的异步加载与视图绑定的是同一个实例
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
