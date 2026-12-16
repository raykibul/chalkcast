// Draws the app icon: a record button in chalk on a school board. Usage: swift scripts/make-icon.swift <AppIcon.appiconset>
// Every size is drawn on its own. Up to 32 pixels there is no grain, frame or piece of chalk, only board, ring and dot.
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// The same numbers on every run, so the pictures only change when the drawing does.
struct Random {
    var state: UInt64
    mutating func next() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return CGFloat((z ^ (z >> 31)) >> 11) / CGFloat(1 << 53)
    }
    mutating func next(_ range: ClosedRange<CGFloat>) -> CGFloat {
        range.lowerBound + next() * (range.upperBound - range.lowerBound)
    }
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let parts = [16, 8, 0].map { CGFloat((hex >> $0) & 0xFF) / 255 }
    return CGColor(colorSpace: space, components: parts + [alpha])!
}

func fill(_ context: CGContext, _ path: CGPath, from top: CGColor, to bottom: CGColor) {
    let box = path.boundingBox
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(
        CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!,
        start: CGPoint(x: box.midX, y: box.maxY),
        end: CGPoint(x: box.midX, y: box.minY),
        options: []
    )
    context.restoreGState()
}

func squircle(_ rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

/// A chalk line through points: many thin bristles that skip where the board is rough.
func chalkLine(_ context: CGContext, _ points: [CGPoint], width: CGFloat, color: CGColor, random: inout Random) {
    context.saveGState()
    context.setLineCap(.round)
    let bristles = Int(width / 1.6)
    for bristle in 0..<bristles {
        let across = (CGFloat(bristle) + random.next()) / CGFloat(bristles) * 2 - 1
        // Pressure is lower at the edges, which therefore break up more.
        let skips = 0.05 + 0.5 * pow(abs(across), 5)
        var index = 0
        while index < points.count - 1 {
            let length = Int(random.next(4...26))
            let end = min(index + length, points.count - 1)
            defer { index = end }
            guard random.next() > skips, end > index else { continue }
            context.setStrokeColor(color.copy(alpha: random.next(0.55...1))!)
            context.setLineWidth(random.next(1.4...3.6))
            for step in index...end {
                let before = points[max(step - 1, 0)]
                let after = points[min(step + 1, points.count - 1)]
                let distance = max(hypot(after.x - before.x, after.y - before.y), 0.001)
                let offset = across * width / 2 + random.next(-0.7...0.7)
                let point = CGPoint(
                    x: points[step].x - (after.y - before.y) / distance * offset,
                    y: points[step].y + (after.x - before.x) / distance * offset
                )
                if step == index { context.move(to: point) } else { context.addLine(to: point) }
            }
            context.strokePath()
        }
    }
    context.restoreGState()
}

/// A circle drawn by hand: not quite round, and the end runs past the start.
func handDrawnCircle(center: CGPoint, radius: CGFloat) -> [CGPoint] {
    stride(from: CGFloat(0), through: 1, by: 0.0025).map { t in
        let angle = (CGFloat(118) - t * 384) * .pi / 180
        let r = radius * (1.035 - 0.075 * t + 0.012 * sin(angle * 2 + 0.6))
        return CGPoint(x: center.x + r * 1.01 * cos(angle), y: center.y + r * sin(angle))
    }
}

/// A piece of chalk lying on the lower edge of the frame, its worn end on the left.
func pieceOfChalk(_ context: CGContext, in rect: CGRect, light: CGColor, dark: CGColor, unit: CGFloat) {
    let radius = rect.height * 0.3
    let body = CGMutablePath()
    body.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8 * unit), blur: 14 * unit, color: color(0x000000, 0.55))
    context.addPath(body)
    context.setFillColor(dark)
    context.fillPath()
    context.restoreGState()
    fill(context, body, from: light, to: dark)
}

func drawIcon(pixels: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    let unit = CGFloat(pixels) / 1024
    let isSmall = pixels <= 32
    // Apple's icon grid: the shape fills 824 of 1024. Small sizes keep their edges on whole pixels.
    let inset = isSmall ? (CGFloat(pixels) * 0.0977).rounded(.down) / unit : 100
    let shape = CGRect(x: inset, y: inset, width: 1024 - 2 * inset, height: 1024 - 2 * inset)
    let outline = squircle(shape, radius: shape.width * 0.225)
    context.scaleBy(x: unit, y: unit)

    context.saveGState()
    // Shadows ignore the scale of the context.
    context.setShadow(
        offset: CGSize(width: 0, height: -12 * unit),
        blur: 28 * unit,
        color: color(0x000000, isSmall ? 0.25 : 0.35)
    )
    context.addPath(outline)
    context.setFillColor(color(0x1F4D3D))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(outline)
    context.clip()
    if isSmall {
        let center = CGPoint(x: 512, y: 512)
        fill(context, outline, from: color(0x2F6E57), to: color(0x1A4536))
        let ring: CGFloat = pixels <= 16 ? 1.5 / unit : 2.8 / unit
        let radius: CGFloat = pixels <= 16 ? 5.25 / unit : 9 / unit
        let dot: CGFloat = pixels <= 16 ? 2.4 / unit : 4.6 / unit
        context.setStrokeColor(color(0xFDFBF3))
        context.setLineWidth(ring)
        context.strokeEllipse(
            in: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
        )
        context.setFillColor(color(0xFF7A66))
        context.fillEllipse(in: CGRect(x: center.x - dot, y: center.y - dot, width: 2 * dot, height: 2 * dot))
    } else {
        // Wooden frame.
        fill(context, outline, from: color(0xE2B27A), to: color(0xA9713C))
        let boardRect = shape.insetBy(dx: 40, dy: 40)
        let board = squircle(boardRect, radius: boardRect.width * 0.205)
        fill(context, board, from: color(0x2E6B55), to: color(0x173E31))

        context.saveGState()
        context.addPath(board)
        context.clip()
        // The frame throws a shadow on the board.
        context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: color(0x000000, 0.6))
        let surroundings = CGMutablePath()
        surroundings.addRect(shape.insetBy(dx: -100, dy: -100))
        surroundings.addPath(board)
        context.addPath(surroundings)
        context.setFillColor(color(0x8A5A2E))
        context.fillPath(using: .evenOdd)
        context.setShadow(offset: .zero, blur: 0, color: nil)

        var random = Random(state: 7)
        // Wiped chalk dust.
        for _ in 0..<26 {
            let start = CGPoint(x: random.next(60...760), y: random.next(180...860))
            let sweep = CGMutablePath()
            sweep.move(to: start)
            sweep.addQuadCurve(
                to: CGPoint(x: start.x + random.next(180...420), y: start.y + random.next(-30...90)),
                control: CGPoint(x: start.x + 140, y: start.y + random.next(20...110))
            )
            context.addPath(sweep)
            context.setLineCap(.round)
            context.setLineWidth(random.next(30...90))
            context.setStrokeColor(color(0xFFFFFF, 0.012))
            context.strokePath()
        }

        // Pixels are scarce at 64, so lines get heavier there.
        let weight: CGFloat = pixels <= 64 ? 1.2 : 1
        let white = color(0xFCFAF2)
        // Leaves room for the chalk on the lower edge.
        let center = CGPoint(x: 512, y: 540)
        let circle = handDrawnCircle(center: center, radius: 250)
        // Chalk dust between the bristles. It also keeps the ring bright when pixels are few.
        context.addLines(between: circle)
        context.setLineWidth(54 * weight)
        context.setLineCap(.butt)
        context.setLineJoin(.round)
        context.setStrokeColor(white.copy(alpha: pixels <= 128 ? 0.65 : 0.3)!)
        context.strokePath()
        chalkLine(context, circle, width: 62 * weight, color: white, random: &random)

        // The dot is scribbled in: a spiral from the middle outwards.
        let spiral = stride(from: CGFloat(0), through: 1, by: 0.0015).map { t in
            let angle = t * 6 * 2 * .pi
            // The last turn is round, so the scribble has a clean edge.
            let radius = 106 * min(t * 1.25, 1)
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        context.setFillColor(color(0xF0604E, 0.8))
        context.fillEllipse(in: CGRect(x: center.x - 112, y: center.y - 112, width: 224, height: 224))
        chalkLine(context, spiral, width: 44, color: color(0xFF8371), random: &random)
        context.restoreGState()
        let ledge = boardRect.minY - 2
        pieceOfChalk(
            context,
            in: CGRect(x: 496, y: ledge, width: 190, height: 50),
            light: color(0xFFFFFF),
            dark: color(0xCBC3B1),
            unit: unit
        )
        pieceOfChalk(
            context,
            in: CGRect(x: 710, y: ledge, width: 84, height: 50),
            light: color(0xFF9C8C),
            dark: color(0xC9503F),
            unit: unit
        )
    }
    context.restoreGState()
    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon.swift <folder of AppIcon.appiconset>")
    exit(64)
}
let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var entries: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let url = folder.appending(path: name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, drawIcon(pixels: points * scale), nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write \(url.path)") }
        entries.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appending(path: "Contents.json"))
