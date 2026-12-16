import AppKit

// 生成 App 图标源图（蓝色底 + 白色「口」字，与 Mac 端头像同款）。
// 注意：NSImage 在 Retina 下会输出 2x，因此 build-native-swiftui.js 之后
// 会用 sips 统一压成 iOS 要求的 1024x1024、无 alpha 的 PNG。

let size = CGSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()

let rect = NSRect(origin: .zero, size: size)
NSColor(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1).setFill()
rect.fill()

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 640, weight: .semibold),
    .foregroundColor: NSColor.white,
    .paragraphStyle: paragraph
]
let glyph = NSString(string: "口")
let textSize = glyph.size(withAttributes: attrs)
let textRect = NSRect(
    x: (size.width - textSize.width) / 2,
    y: (size.height - textSize.height) / 2 - 30,
    width: textSize.width,
    height: textSize.height
)
glyph.draw(in: textRect, withAttributes: attrs)

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fputs("icon render failed\n", stderr)
    exit(1)
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-raw.png"
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
