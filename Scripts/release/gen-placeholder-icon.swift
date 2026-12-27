// gen-placeholder-icon.swift
//
// Writes a placeholder app icon PNG of the given size to the given path:
// a 4x4 grid of rounded squares on a dark rounded-square tile.
// Used by assemble-app.sh as a fallback when AppShell/AppIcon.iconset/ is
// empty — generates a recognizable placeholder so codesign / iconutil /
// Finder don't see a missing-icon edge case.
//
// Usage:
//   swift gen-placeholder-icon.swift <size> <output.png>
//
// Intentionally dependency-free: runs off the Swift toolchain that already
// has to be present to build the app. Ten invocations for the ten iconset
// sizes would be slow, so assemble-app.sh renders one master at 1024 and
// uses `sips` to downscale.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3, let size = Int(args[1]), size > 0 else {
    FileHandle.standardError.write(Data("usage: gen-placeholder-icon.swift <size> <output.png>\n".utf8))
    exit(2)
}

let path = args[2]
let bytesPerRow = size * 4

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: bytesPerRow,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    FileHandle.standardError.write(Data("failed to create CGContext\n".utf8))
    exit(1)
}

let s = CGFloat(size)

// Dark indigo tile with the standard macOS icon margin.
let tileInset = s * 0.08
let tile = CGRect(x: tileInset, y: tileInset, width: s - tileInset * 2, height: s - tileInset * 2)
ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.11, blue: 0.24, alpha: 1.0))
ctx.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
ctx.fillPath()

// 4x4 grid of rounded squares, like a Home Screen page.
let gridInset = tile.width * 0.14
let gap = tile.width * 0.045
let cell = (tile.width - gridInset * 2 - gap * 3) / 4
ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 1.0, alpha: 1.0))
for row in 0..<4 {
    for col in 0..<4 {
        let rect = CGRect(
            x: tile.minX + gridInset + CGFloat(col) * (cell + gap),
            y: tile.minY + gridInset + CGFloat(row) * (cell + gap),
            width: cell,
            height: cell
        )
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: cell * 0.28, cornerHeight: cell * 0.28, transform: nil))
        ctx.fillPath()
    }
}

guard let image = ctx.makeImage() else {
    FileHandle.standardError.write(Data("failed to rasterize image\n".utf8))
    exit(1)
}

let url = URL(fileURLWithPath: path)
guard let dst = CGImageDestinationCreateWithURL(
    url as CFURL,
    UTType.png.identifier as CFString,
    1,
    nil
) else {
    FileHandle.standardError.write(Data("failed to create image destination\n".utf8))
    exit(1)
}
CGImageDestinationAddImage(dst, image, nil)
guard CGImageDestinationFinalize(dst) else {
    FileHandle.standardError.write(Data("failed to write PNG\n".utf8))
    exit(1)
}
