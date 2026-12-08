// Generate the layered tvOS icon and Top Shelf artwork at native pixel sizes.
import AppKit

let root = URL(fileURLWithPath: ".build/Assets.xcassets")
let brand = root.appendingPathComponent("Churn.brandassets")
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: rgb, components: components + [1])!
}

func drawBackground(_ ctx: CGContext) {
    let colors = [0x241341, 0x150a25, 0x0f0616].map(color)
    let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: -120, y: 120), end: CGPoint(x: 110, y: -120),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// Keep the arcs on one parallax plane so the gaps stay open when the tile tilts.
// Stagger the tips to suggest a sound wave unfurling from the center of the C.
func drawEcho(_ ctx: CGContext) {
    let palette = [(0x8815f8, 0xff2172), (0xcf13c1, 0xff4327), (0xff2067, 0xff7908),
                   (0xff501f, 0xffaf18), (0xffad27, 0xffeda2)]
    ctx.setLineCap(.round)
    ctx.setLineWidth(12)
    for (index, pair) in palette.enumerated() {
        let ring = CGFloat(index)
        let radius = 85 - 15 * ring
        let phase = 0.135 * ring
        let colors = [color(pair.0), color(pair.1)]
        let gradient = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
        ctx.saveGState()
        ctx.addArc(center: CGPoint(x: 7 + ring, y: 0), radius: radius,
                   startAngle: 0.37 + phase, endAngle: 5.39 + phase, clockwise: false)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: -0.6 * radius, y: -radius),
                               end: CGPoint(x: 0.55 * radius, y: radius),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

func catalog(_ folder: URL, _ fields: [String: Any] = [:]) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var contents = fields
    contents["info"] = ["author": "xcode", "version": 1]
    try JSONSerialization.data(withJSONObject: contents).write(to: folder.appendingPathComponent("Contents.json"))
}

func paint(_ folder: URL, _ w: Int, _ h: Int, _ scales: [Int], _ part: String) throws {
    try catalog(folder, ["images": scales.map { ["scale": "\($0)x", "filename": "\($0).png", "idiom": "tv"] }])
    for scale in scales {
        let opaque = part == "Back" || part == "Shelf"
        let ctx = CGContext(data: nil, width: w * scale, height: h * scale, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb,
                            bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
        ctx.translateBy(x: CGFloat(w * scale) / 2, y: CGFloat(h * scale) / 2)
        let unit = CGFloat(h * scale) / 240
        ctx.scaleBy(x: unit, y: unit)
        if opaque { drawBackground(ctx) }
        if part != "Back" { drawEcho(ctx) }
        let png = NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png, properties:[:])!
        try png.write(to:folder.appendingPathComponent("\(scale).png"))
    }
}

try catalog(root)
var assets = [[String:String]]()
for (w,h) in [(400,240),(1280,768)] {
    let path = "\(w).imagestack"
    let stack = brand.appendingPathComponent(path)
    assets.append(["role":"primary-app-icon","idiom":"tv","size":"\(w)x\(h)","filename":path])
    let layers = ["Front","Back"]
    try catalog(stack, ["layers":layers.map { ["filename":"\($0).imagestacklayer"] }])
    for part in layers {
        let layer = stack.appendingPathComponent("\(part).imagestacklayer")
        try catalog(layer)
        try paint(layer.appendingPathComponent("Content.imageset"),w,h,w == 400 ? [1,2] : [1],part)
    }
}
for w in [1920,2320] {
    let path = "\(w).imageset"
    assets.append(["role": w==1920 ? "top-shelf-image" : "top-shelf-image-wide", "idiom":"tv",
                   "size":"\(w)x720","filename":path])
    try paint(brand.appendingPathComponent(path),w,720,[1,2],"Shelf")
}
try catalog(brand, ["assets":assets])
