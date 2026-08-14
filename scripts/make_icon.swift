import AppKit

// 生成一个 1024x1024 的应用图标 PNG
let size = NSSize(width: 1024, height: 1024)
let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let image = NSImage(size: size, flipped: false) { rect in
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.90, alpha: 1),
        NSColor(calibratedRed: 0.32, green: 0.13, blue: 0.66, alpha: 1),
    ])!
    gradient.draw(in: rect, angle: -60)

    // 玻璃质感圆角面板
    NSColor.white.withAlphaComponent(0.10).setFill()
    NSBezierPath(roundedRect: NSRect(x: rect.width * 0.16, y: rect.height * 0.14,
                                     width: rect.width * 0.68, height: rect.height * 0.68),
                 xRadius: 90, yRadius: 90).fill()

    // 主标题 DSH
    let text = "DSH" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.boldSystemFont(ofSize: 300),
        .foregroundColor: NSColor.white,
    ]
    let ts = text.size(withAttributes: attrs)
    text.draw(at: NSPoint(x: (rect.width - ts.width) / 2, y: (rect.height - ts.height) / 2 + 90),
              withAttributes: attrs)

    // 副标题 Workbench
    let sub = "Workbench" as NSString
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 96, weight: .medium),
        .foregroundColor: NSColor.white.withAlphaComponent(0.85),
    ]
    let ss = sub.size(withAttributes: subAttrs)
    sub.draw(at: NSPoint(x: (rect.width - ss.width) / 2, y: (rect.height - ts.height) / 2 + 90 - ts.height - 46),
             withAttributes: subAttrs)

    return true
}

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write("图标生成失败\n".data(using: .utf8)!)
    exit(1)
}
try! png.write(to: URL(fileURLWithPath: outPath))
print("icon written: \(outPath)")
