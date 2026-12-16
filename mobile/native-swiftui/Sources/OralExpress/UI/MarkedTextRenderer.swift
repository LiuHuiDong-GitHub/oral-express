//  MarkedTextRenderer.swift
//  把 Evaluator 的标红片段渲染成彩色文字。
//  对应 styles.css 的 .w-ok / .w-bad / .w-arrow / .w-fix / .w-miss / .w-extra。

import SwiftUI

struct MarkedTextRenderer: View {
    let segments: [MarkedSegment]
    var fontSize: CGFloat = 17

    var body: some View {
        Text(attributed)
            .font(.system(size: fontSize))
            .multilineTextAlignment(.center)
            .accessibilityLabel(plainText)
    }

    private var plainText: String {
        segments.map(\.text).joined(separator: " ")
    }

    private var attributed: AttributedString {
        var output = AttributedString()
        for (index, segment) in segments.enumerated() {
            var piece = AttributedString(segment.text)
            switch segment.kind {
            case .ok:
                piece.foregroundColor = Color(0x1C1917)
            case .bad:
                piece.foregroundColor = Color(0xDC2626)
                piece.strikethroughStyle = .single
            case .arrow:
                piece.foregroundColor = Color(0xA8A29E)
            case .fix:
                piece.foregroundColor = Color(0x16A34A)
                piece.font = .system(size: fontSize, weight: .semibold)
            case .miss:
                piece.foregroundColor = Color(0x2563EB)
                piece.font = .system(size: fontSize, weight: .semibold)
            case .extra:
                piece.foregroundColor = Color(0xDC2626).opacity(0.85)
                piece.strikethroughStyle = .single
            }
            if index > 0 { output.append(AttributedString(" ")) }
            output.append(piece)
        }
        return output
    }
}
