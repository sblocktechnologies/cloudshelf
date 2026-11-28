#!/usr/bin/env xcrun swift
import AppKit
import Foundation

struct Spine: Decodable {
    let output: String
    let width: Int?
    let height: Int?
    let title: String
    let creator: String?
    let catalog: String?
    let baseColor: String
    let accentColor: String?
    let textColor: String?
    let fontName: String?
    let style: String?
    let logo: String?
    let logoWidth: Double?
    let logoBackgroundColor: String?
    let logoUpright: Bool?
}

func color(_ hex: String) -> NSColor {
    let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt64(clean, radix: 16) ?? 0
    let r = CGFloat((value >> 16) & 255) / 255
    let g = CGFloat((value >> 8) & 255) / 255
    let b = CGFloat(value & 255) / 255
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
}

func font(named name: String?, size: CGFloat, bold: Bool = false) -> NSFont {
    if let name, let candidate = NSFont(name: name, size: size) { return candidate }
    return bold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size)
}

func fitFont(text: String, named: String?, maxSize: CGFloat, maxWidth: CGFloat, bold: Bool) -> NSFont {
    var size = maxSize
    while size > 20 {
        let candidate = font(named: named, size: size, bold: bold)
        let measured = (text as NSString).size(withAttributes: [.font: candidate]).width
        if measured <= maxWidth { return candidate }
        size -= 2
    }
    return font(named: named, size: size, bold: bold)
}

func drawCentered(_ text: String, rect: NSRect, font: NSFont, color: NSColor) {
    let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    let size = (text as NSString).size(withAttributes: attrs)
    (text as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - size.height / 2, width: rect.width, height: size.height + 4), withAttributes: attrs)
}

func generate(_ spine: Spine) throws {
    let w = spine.width ?? 1600
    let h = spine.height ?? 180
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let graphics = NSGraphicsContext(bitmapImageRep: rep) else { throw NSError(domain: "spine", code: 1) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    defer { NSGraphicsContext.restoreGraphicsState() }
    let bounds = NSRect(x: 0, y: 0, width: w, height: h)
    color(spine.baseColor).setFill(); bounds.fill()
    let foreground = color(spine.textColor ?? "FFFFFF")
    let style = spine.style ?? "standard"

    // The bitmap is printable spine artwork. Case rails, fold marks, crop bars, and
    // arbitrary accent bands do not belong in it. Physical construction is drawn
    // outside the artwork panel by the client.

    var left: CGFloat = style == "book" ? 160 : 82
    if let logoPath = spine.logo, let logo = NSImage(contentsOfFile: logoPath) {
        if spine.logoUpright == true {
            // Reserve a compact platform header. Counter-rotate the wide wordmark so
            // it is upright and spans the physical spine after the final bitmap turn.
            let headerLength: CGFloat = 220.0
            if let background = spine.logoBackgroundColor {
                color(background).setFill()
                NSRect(x: 0.0, y: 0.0, width: headerLength, height: CGFloat(h)).fill()
            }
            let targetWidth = CGFloat(h) * 0.82
            let targetHeight = targetWidth * logo.size.height / logo.size.width
            graphics.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: headerLength / 2.0, yBy: CGFloat(h) / 2.0)
            transform.rotate(byDegrees: 90.0)
            transform.concat()
            logo.draw(in: NSRect(x: -targetWidth / 2.0, y: -targetHeight / 2.0,
                                 width: targetWidth, height: targetHeight),
                      from: .zero, operation: .sourceOver, fraction: 1)
            graphics.restoreGraphicsState()
            left = headerLength + 24.0
        } else {
            let defaultLogoWidth: CGFloat = style == "game" ? min(320.0, CGFloat(w) * 0.22) : 130.0
            let logoWidth = spine.logoWidth.map { CGFloat($0) } ?? defaultLogoWidth
            let box = NSRect(x: 28.0, y: 12.0, width: logoWidth, height: CGFloat(h) - 24.0)
            if let background = spine.logoBackgroundColor {
                color(background).setFill()
                NSRect(x: box.minX - 12.0, y: 0.0, width: box.width + 24.0, height: CGFloat(h)).fill()
            }
            let scale = min(box.width / logo.size.width, box.height / logo.size.height)
            let targetWidth = logo.size.width * scale
            let targetHeight = logo.size.height * scale
            let target = NSRect(x: box.midX - targetWidth / 2.0, y: box.midY - targetHeight / 2.0,
                                width: targetWidth, height: targetHeight)
            logo.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
            left = box.maxX + 24.0
        }
    }
    let rightReserve: CGFloat = spine.catalog == nil ? 70 : 300
    let creator = spine.creator?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let titleArea = NSRect(x: left, y: 0, width: CGFloat(w) - left - rightReserve, height: CGFloat(h))
    let titleFont = fitFont(text: spine.title, named: spine.fontName, maxSize: CGFloat(h) * 0.43, maxWidth: titleArea.width, bold: true)
    drawCentered(spine.title, rect: creator.isEmpty ? titleArea : NSRect(x: titleArea.minX, y: CGFloat(h) * 0.23, width: titleArea.width, height: CGFloat(h) * 0.68), font: titleFont, color: foreground)
    if !creator.isEmpty {
        let creatorFont = fitFont(text: creator, named: spine.fontName, maxSize: CGFloat(h) * 0.20, maxWidth: titleArea.width, bold: false)
        drawCentered(creator, rect: NSRect(x: titleArea.minX, y: 5, width: titleArea.width, height: CGFloat(h) * 0.30), font: creatorFont, color: foreground.withAlphaComponent(0.88))
    }
    if let catalog = spine.catalog, !catalog.isEmpty {
        let catalogFont = fitFont(text: catalog, named: "Helvetica Neue", maxSize: CGFloat(h) * 0.18, maxWidth: 250, bold: true)
        drawCentered(catalog, rect: NSRect(x: CGFloat(w) - 282, y: 0, width: 245, height: CGFloat(h)), font: catalogFont, color: foreground.withAlphaComponent(0.88))
    }

    graphics.flushGraphics()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "spine", code: 1) }
    let output = URL(fileURLWithPath: spine.output)
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    let horizontal = output.deletingPathExtension().appendingPathExtension("horizontal.png")
    try png.write(to: horizontal)
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
    process.arguments = ["-r", "90", horizontal.path, "--out", output.path]
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw NSError(domain: "sips", code: Int(process.terminationStatus)) }
    try? FileManager.default.removeItem(at: horizontal)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: generate-physical-spines.swift MANIFEST.json\n".utf8)); exit(2)
}
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let spines = try JSONDecoder().decode([Spine].self, from: data)
for spine in spines { try generate(spine) }
print("Generated \(spines.count) physical spine assets.")
