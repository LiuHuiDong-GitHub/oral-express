//  SentenceFit.swift
//  中文原句的自适应字号：用 UIKit 文本排版引擎真实测量行数，
//  在保证「不超过指定行数」的前提下取尽可能大的字号；一行放得下时保持原字号。

import UIKit

enum SentenceFit {

    /// 返回能排进 maxLines 行的最大字号（从 base 起每 0.5pt 逐档尝试）。
    /// 一行放得下时直接返回 base —— 也就是短句仍用现有字号显示。
    static func fittedFontSize(text: String,
                               base: CGFloat,
                               minSize: CGFloat,
                               width: CGFloat,
                               maxLines: Int) -> CGFloat {
        guard !text.isEmpty, width > 0, maxLines > 0 else { return base }
        if lineCount(text: text, fontSize: base, width: width) <= maxLines { return base }
        var size = base
        while size > minSize {
            size -= 0.5
            if lineCount(text: text, fontSize: size, width: width) <= maxLines { return size }
        }
        return minSize
    }

    /// 估算在给定宽度与字号下排出的行数。
    static func lineCount(text: String, fontSize: CGFloat, width: CGFloat) -> Int {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        let bounding = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        let lineHeight = font.lineHeight
        guard lineHeight > 0 else { return 1 }
        return max(1, Int((bounding.height / lineHeight).rounded()))
    }
}
