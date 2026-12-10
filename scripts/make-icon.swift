import AppKit
// Usage: make-icon.swift <sortie.png> [--mac]
// iOS masks the square itself; macOS expects the rounded shape inside a transparent margin.
let size = 1024.0
let mac = CommandLine.arguments.contains("--mac")
let inset = mac ? 100.0 : 0
let body = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let scale = body.width / size
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
NSColor(srgbRed: 0.08, green: 0.25, blue: 0.21, alpha: 1).setFill()
(mac ? NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185) : NSBezierPath(rect: body)).fill()
NSColor(srgbRed: 0.92, green: 0.96, blue: 0.87, alpha: 1).setFill()
for (index, height) in [160.0, 300, 480, 600, 380, 240, 120].enumerated() {
    let rect = NSRect(x: body.minX + (225 + Double(index) * 84) * scale, y: body.minY + (1024 - height) / 2 * scale,
                      width: 44 * scale, height: height * scale)
    NSBezierPath(roundedRect: rect, xRadius: 22 * scale, yRadius: 22 * scale).fill()
}
image.unlockFocus()
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
