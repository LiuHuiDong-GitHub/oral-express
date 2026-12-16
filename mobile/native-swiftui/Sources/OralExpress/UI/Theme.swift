//  Theme.swift
//  与原版 styles.css 的配色一一对应，避免各处硬编码色值漂移。

import SwiftUI

extension Color {
    init(_ hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    // 原版 :root
    static let paper = Color(0xF3EEE4)      // --paper
    static let ink = Color(0x1A1714)        // --ink
    static let bar = Color(0x161310)        // --bar
    static let drawer = Color(0x1C1814)     // .bg-drawer

    // 麦克风径向渐变三段
    static let micLight = Color(0x60A5FA)
    static let micMid = Color(0x2563EB)
    static let micDeep = Color(0x1D4ED8)
}

extension Color {
    private static let avatarPalette: [UInt32] = [
        0x2563EB, 0xD97706, 0x059669, 0xDC2626, 0x7C3AED, 0x0F766E, 0xB45309
    ]

    /// 与 app.js 的 colorFor 完全一致：按字符码求和取模。
    static func avatarColor(for name: String) -> Color {
        var sum = 0
        for ch in name {
            sum = (sum + Int(ch.unicodeScalars.first?.value ?? 0)) % avatarPalette.count
        }
        return Color(avatarPalette[sum])
    }
}
