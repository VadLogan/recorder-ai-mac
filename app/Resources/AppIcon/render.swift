// Re-exports AppIcon.appiconset from the SVG masters here: swift app/Resources/AppIcon/render.swift
import AppKit

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let out = here.deletingLastPathComponent().appending(path: "Assets.xcassets/AppIcon.appiconset")
// Design 01 "Direction A at real sizes": simplified drawings below 128 px.
func master(_ px: Int) -> String { px <= 16 ? "icon-16" : px <= 32 ? "icon-32" : px <= 64 ? "icon-64" : "icon" }

var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = pt * scale
        let svg = NSImage(contentsOf: here.appending(path: master(px) + ".svg"))!
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        svg.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try! rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: out.appending(path: "Contents.json"))
