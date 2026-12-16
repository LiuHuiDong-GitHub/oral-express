//  OralExpressApp.swift
//  原生 SwiftUI App 入口（iPhone / iPad 通用）。

import SwiftUI

@main
struct OralExpressApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
