import AppKit
import Foundation

// Exit 0 when a simulator capture is almost entirely black, which is what a
// missed launch leaves behind. Exit 1 when the frame has real content.
guard CommandLine.arguments.count == 2 else {
    fputs("usage: screenshot-is-blank.swift <shot.png>\n", stderr)
    exit(2)
}

let path = CommandLine.arguments[1]
guard let image = NSImage(contentsOfFile: path),
      let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff) else {
    fputs("could not read \(path)\n", stderr)
    exit(2)
}

var dark = 0
var total = 0
let step = 8
for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
    for x in stride(from: 0, to: rep.pixelsWide, by: step) {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        total += 1
        if color.redComponent < 0.04 && color.greenComponent < 0.04 && color.blueComponent < 0.04 {
            dark += 1
        }
    }
}

guard total > 0 else { exit(2) }
exit(Double(dark) / Double(total) > 0.92 ? 0 : 1)
