// アプリアイコン(1024px PNG)を描く: 青い角丸の板に、白い丸と波紋
import AppKit
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 1),
           ending: NSColor(calibratedRed: 0.36, green: 0.20, blue: 0.85, alpha: 1))!.draw(in: bg, angle: -60)
let c = NSPoint(x: 512, y: 512)
for (r, a) in [(300.0, 0.18), (220.0, 0.32)] {
    let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ring.lineWidth = 26
    NSColor.white.withAlphaComponent(a).setStroke()
    ring.stroke()
}
let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 130, y: c.y - 130, width: 260, height: 260))
NSColor.white.setFill(); dot.fill()
NSColor(calibratedWhite: 0, alpha: 0.75).setStroke(); dot.lineWidth = 14; dot.stroke()
let center = NSBezierPath(ovalIn: NSRect(x: c.x - 22, y: c.y - 22, width: 44, height: 44))
NSColor(calibratedWhite: 0.1, alpha: 1).setFill(); center.fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
