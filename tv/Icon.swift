// Generate the layered tvOS icon and Top Shelf artwork at native pixel sizes.
import AppKit

let root = URL(fileURLWithPath: ".build/Assets.xcassets")
let brand = root.appendingPathComponent("Churn.brandassets")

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
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
        ctx.translateBy(x: CGFloat(w * scale) / 2, y: CGFloat(h * scale) / 2)
        let unit = CGFloat(h * scale) / 240
        ctx.scaleBy(x: unit, y: unit)
        if opaque {
            let colors = [CGColor(red:0.12, green:0.08, blue:0.33, alpha:1),
                          CGColor(red:0.01, green:0.025, blue:0.09, alpha:1)]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations:nil)!
            ctx.drawRadialGradient(gradient, startCenter:.zero, startRadius:0, endCenter:.zero, endRadius:200,
                                   options:.drawsAfterEndLocation)
        }
        if part != "Back" {
            ctx.setLineCap(.round)
            for i in 0...42 {
                let k = Double(i)/42
                ctx.setStrokeColor(red:0.22+0.68*k, green:0.99-0.72*k, blue:0.94, alpha:0.94)
                ctx.setLineWidth(1.8)
                for j in 0...320 {
                    let a = Double(j) * .pi/160
                    let r = 67 + 21 * sin(3*a+3.9*k) + 11 * cos(5*a-5*k)
                    let p = CGPoint(x: 1.36*r*cos(a) + 16*sin(6*k), y: 0.96*r*sin(a))
                    if j == 0 { ctx.move(to:p) } else { ctx.addLine(to:p) }
                }
                ctx.strokePath()
            }
        }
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
