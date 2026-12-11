// make-icon.swift — AppIcon.icns 생성. 외부 도구 없이 AppKit + sips + iconutil 만 사용. 실행: swift make-icon.swift
// 디자인: 둥근 사각형 남색→보라 그라데이션, 중앙 흰 노트북(SF Symbol laptopcomputer), 우상단 노란 해 글로우.
import AppKit

let px = 1024
let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let iconset = dir.appendingPathComponent("AppIcon.iconset")

/// SF Symbol 을 단색으로 칠한 이미지.
func symbol(_ name: String, pt: CGFloat, color: NSColor) -> NSImage {
    let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pt, weight: .medium))!
    let out = NSImage(size: base.size)
    out.lockFocus()
    base.draw(in: NSRect(origin: .zero, size: base.size))
    color.set()
    NSRect(origin: .zero, size: base.size).fill(using: .sourceIn)
    out.unlockFocus()
    return out
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: px, height: px)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let size = CGFloat(px)
let inset = size * 0.1                                    // macOS 아이콘 표준 여백
let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.38, alpha: 1),
                    NSColor(calibratedRed: 0.45, green: 0.26, blue: 0.82, alpha: 1)])!.draw(in: shape, angle: -60)

let sunCenter = NSPoint(x: rect.maxX - rect.width * 0.26, y: rect.maxY - rect.height * 0.26)
let glowR = rect.width * 0.34
shape.addClip()
NSGradient(colorsAndLocations: (NSColor(calibratedRed: 1, green: 0.85, blue: 0.35, alpha: 0.5), 0), (NSColor(calibratedRed: 1, green: 0.85, blue: 0.35, alpha: 0.12), 0.5), (NSColor(calibratedRed: 1, green: 0.85, blue: 0.35, alpha: 0), 1))!
    .draw(in: NSBezierPath(ovalIn: NSRect(x: sunCenter.x - glowR, y: sunCenter.y - glowR, width: glowR * 2, height: glowR * 2)),
          relativeCenterPosition: .zero)

let sun = symbol("sun.max.fill", pt: rect.width * 0.22, color: NSColor(calibratedRed: 1, green: 0.80, blue: 0.25, alpha: 1))
sun.draw(in: NSRect(x: sunCenter.x - sun.size.width / 2, y: sunCenter.y - sun.size.height / 2, width: sun.size.width, height: sun.size.height))

let laptop = symbol("laptopcomputer", pt: rect.width * 0.5, color: .white)
laptop.draw(in: NSRect(x: rect.midX - laptop.size.width / 2, y: rect.midY - laptop.size.height / 2 - rect.height * 0.07,
                       width: laptop.size.width, height: laptop.size.height))
NSGraphicsContext.restoreGraphicsState()

try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let master = iconset.appendingPathComponent("icon_512x512@2x.png")
try! rep.representation(using: .png, properties: [:])!.write(to: master)
let preview = dir.appendingPathComponent("AppIcon-preview.png"); try? FileManager.default.removeItem(at: preview); try! FileManager.default.copyItem(at: master, to: preview)

func sh(_ args: [String]) { let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst()); try! p.run(); p.waitUntilExit() }
for (name, n) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512)] {
    sh(["/usr/bin/sips", "-z", "\(n)", "\(n)", master.path, "--out", iconset.appendingPathComponent("icon_\(name).png").path])
}
sh(["/usr/bin/iconutil", "-c", "icns", iconset.path, "-o", dir.appendingPathComponent("AppIcon.icns").path])
try? FileManager.default.removeItem(at: iconset)
print("AppIcon.icns 생성")
