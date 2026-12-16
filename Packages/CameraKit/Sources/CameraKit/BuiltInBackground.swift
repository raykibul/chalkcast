import CoreGraphics

/// Classroom backgrounds drawn in code, so they are sharp at any size and add nothing to the download.
public enum BuiltInBackground: String, CaseIterable, Sendable {
    case chalkboard
    case bookshelf
    case sunnyWall
    case calmGradient

    /// Draws the background. Also useful for the thumbnails in a picker.
    public func makeImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0,
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: PixelBuffers.sRGB,
                bitmapInfo: PixelBuffers.bgraPremultiplied
            )
        else { return nil }
        // Everything below is laid out on a canvas 1 unit high with the origin at the bottom left.
        context.scaleBy(x: CGFloat(height), y: CGFloat(height))
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(width) / CGFloat(height), height: 1)
        switch self {
        case .chalkboard: Self.drawChalkboard(in: context, canvas)
        case .bookshelf: Self.drawBookshelf(in: context, canvas)
        case .sunnyWall: Self.drawSunnyWall(in: context, canvas)
        case .calmGradient: Self.gradient(in: context, canvas, top: (0.36, 0.55, 0.78), bottom: (0.80, 0.87, 0.93))
        }
        return context.makeImage()
    }

    private typealias RGB = (CGFloat, CGFloat, CGFloat)

    private static func color(_ rgb: RGB, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha)
    }

    private static func fill(_ context: CGContext, _ rect: CGRect, _ rgb: RGB, _ alpha: CGFloat = 1) {
        context.setFillColor(color(rgb, alpha))
        context.fill(rect)
    }

    private static func gradient(in context: CGContext, _ rect: CGRect, top: RGB, bottom: RGB) {
        guard
            let gradient = CGGradient(
                colorsSpace: PixelBuffers.sRGB,
                colors: [color(bottom), color(top)] as CFArray,
                locations: nil
            )
        else { return }
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: rect.minY),
            end: CGPoint(x: 0, y: rect.maxY),
            options: []
        )
        context.restoreGState()
    }

    private static func drawChalkboard(in context: CGContext, _ canvas: CGRect) {
        fill(context, canvas, (0.55, 0.38, 0.24))
        let board = canvas.insetBy(dx: 0.04, dy: 0.04)
        gradient(in: context, board, top: (0.16, 0.33, 0.27), bottom: (0.12, 0.26, 0.21))
        // Wiped chalk: wide, faint strokes.
        context.saveGState()
        context.clip(to: board)
        context.setLineCap(.round)
        for index in 0..<7 {
            let y = 0.12 + CGFloat(index) * 0.13
            let x = canvas.width * CGFloat((index * 37) % 100) / 100
            context.setStrokeColor(color((1, 1, 1), 0.025))
            context.setLineWidth(0.09)
            context.move(to: CGPoint(x: x - 0.5, y: y - 0.03))
            context.addLine(to: CGPoint(x: x + 0.5, y: y + 0.04))
            context.strokePath()
        }
        context.restoreGState()
        // Chalk tray with two pieces of chalk.
        fill(context, CGRect(x: 0, y: 0.03, width: canvas.width, height: 0.025), (0.42, 0.28, 0.17))
        fill(context, CGRect(x: canvas.width * 0.12, y: 0.055, width: 0.07, height: 0.014), (0.95, 0.95, 0.92))
        fill(context, CGRect(x: canvas.width * 0.82, y: 0.055, width: 0.05, height: 0.014), (0.96, 0.85, 0.50))
    }

    private static func drawBookshelf(in context: CGContext, _ canvas: CGRect) {
        fill(context, canvas, (0.36, 0.25, 0.17))
        let colors: [RGB] = [
            (0.62, 0.27, 0.23), (0.23, 0.38, 0.50), (0.80, 0.65, 0.36), (0.29, 0.45, 0.35), (0.74, 0.70, 0.62),
            (0.45, 0.31, 0.46), (0.82, 0.48, 0.30),
        ]
        let shelves = 4
        let shelfHeight = 1 / CGFloat(shelves)
        var seed = 7
        for shelf in 0..<shelves {
            let floor = CGFloat(shelf) * shelfHeight + 0.02
            fill(
                context,
                CGRect(x: 0, y: floor, width: canvas.width, height: shelfHeight - 0.02),
                (0.24, 0.16, 0.11)
            )
            var x: CGFloat = 0.01
            while x < canvas.width {
                // A small fixed pseudo-random sequence: the shelf looks the same every time.
                seed = (seed * 73 + 41) % 1009
                let width = 0.022 + CGFloat(seed % 5) * 0.006
                let height = shelfHeight * (0.62 + CGFloat(seed % 7) * 0.035)
                if seed % 11 != 0 {
                    fill(context, CGRect(x: x, y: floor, width: width, height: height), colors[seed % colors.count])
                    fill(
                        context,
                        CGRect(x: x, y: floor + height * 0.75, width: width, height: 0.008),
                        (1, 1, 1),
                        0.35
                    )
                }
                x += width + 0.003
            }
            fill(context, CGRect(x: 0, y: floor - 0.02, width: canvas.width, height: 0.02), (0.48, 0.34, 0.23))
        }
    }

    private static func drawSunnyWall(in context: CGContext, _ canvas: CGRect) {
        gradient(in: context, canvas, top: (0.97, 0.93, 0.85), bottom: (0.91, 0.85, 0.75))
        // Light from a window falling on the wall.
        context.saveGState()
        context.concatenate(CGAffineTransform(a: 1, b: 0.12, c: -0.25, d: 1, tx: canvas.width * 0.22, ty: 0.36))
        for column in 0..<2 {
            for row in 0..<2 {
                let pane = CGRect(x: CGFloat(column) * 0.23, y: CGFloat(row) * 0.25, width: 0.21, height: 0.23)
                fill(context, pane, (1, 0.99, 0.92), 0.65)
            }
        }
        context.restoreGState()
        // Wainscot.
        fill(context, CGRect(x: 0, y: 0, width: canvas.width, height: 0.2), (0.80, 0.72, 0.62))
        fill(context, CGRect(x: 0, y: 0.2, width: canvas.width, height: 0.012), (0.70, 0.61, 0.51))
    }
}
