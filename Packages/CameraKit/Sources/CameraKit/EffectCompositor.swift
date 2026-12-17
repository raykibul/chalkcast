import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal

/// Combines a camera picture and a person mask into the finished frame. Used from the pipeline queue only.
final class EffectCompositor {
    private let context: CIContext
    private let pool = PixelBufferPool()
    private var background: (replacement: BackgroundReplacement, size: CGSize, image: CIImage)?

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "CameraKit"]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    /// Renders one frame and waits until the pixels are there. A missing mask counts as "nobody in the picture", so a
    /// failed segmentation never shows the room the teacher wanted hidden.
    /// Returns nil when no output buffer is free.
    func render(
        _ picture: CVPixelBuffer,
        mask: CVPixelBuffer?,
        effect: BackgroundEffect,
        outline: PersonOutline? = nil,
        fineEdges: Bool = false,
        mirrored: Bool
    ) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(picture)
        let height = CVPixelBufferGetHeight(picture)
        guard let output = pool.makeBuffer(width: width, height: height) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)

        var camera = CIImage(cvPixelBuffer: picture)
        if mirrored { camera = camera.oriented(.upMirrored) }
        let result: CIImage
        if effect.needsMask {
            let guide = fineEdges ? CIImage(cvPixelBuffer: picture) : nil
            var person =
                mask.map { Self.refine($0, for: bounds, guide: guide) } ?? CIImage(color: .black).cropped(to: bounds)
            if mirrored { person = person.oriented(.upMirrored) }
            result = composite(camera, person: person, effect: effect, outline: outline, bounds: bounds)
        } else {
            result = camera
        }

        let destination = CIRenderDestination(pixelBuffer: output)
        destination.alphaMode = .premultiplied
        destination.colorSpace = PixelBuffers.sRGB
        do {
            try context.startTask(toClear: destination)
            _ = try context.startTask(toRender: result.cropped(to: bounds), to: destination).waitUntilCompleted()
        } catch {
            log.error("Compositing failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return output
    }

    private func composite(
        _ camera: CIImage,
        person: CIImage,
        effect: BackgroundEffect,
        outline: PersonOutline?,
        bounds: CGRect
    ) -> CIImage {
        let behind: CIImage
        switch effect {
        case .none:
            return camera
        case .remove:
            behind =
                outline.map { Self.draw($0, around: person, bounds: bounds) } ?? CIImage.clear.cropped(to: bounds)
        case .blur(let strength):
            behind = Self.blurredRoom(camera, person: person, strength: strength, bounds: bounds)
        case .replace(.color(let red, let green, let blue)):
            let color = CIColor(red: red, green: green, blue: blue, alpha: 1, colorSpace: PixelBuffers.sRGB)
            behind = CIImage(color: color ?? .black).cropped(to: bounds)
        case .replace(let replacement):
            behind = backgroundImage(replacement, bounds: bounds)
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = camera
        blend.backgroundImage = behind
        blend.maskImage = person
        return blend.outputImage ?? CIImage.clear.cropped(to: bounds)
    }

    /// The border alone, to go behind the person. Where the frame cuts the person off there is none, because the mask
    /// continues beyond it.
    private static func draw(_ outline: PersonOutline, around person: CIImage, bounds: CGRect) -> CIImage {
        // A blurred mask falls off evenly around the person. Cutting it off low gives a wider shape with smooth, round
        // corners, which also hides small flaws of the mask.
        let (sigma, low, high) =
            switch outline.style {
            case .line: (0.0075, 0.08, 0.2)
            case .glow: (0.028, 0.02, 0.6)
            }
        let soft = person.clampedToExtent().applyingGaussianBlur(sigma: Double(bounds.height) * sigma)
        let color = CIColor(
            red: outline.red,
            green: outline.green,
            blue: outline.blue,
            alpha: 1,
            colorSpace: PixelBuffers.sRGB
        )
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = CIImage(color: color ?? .white).cropped(to: bounds)
        blend.backgroundImage = CIImage.clear.cropped(to: bounds)
        blend.maskImage = stretch(soft, from: low, to: high).cropped(to: bounds)
        return blend.outputImage ?? CIImage.clear.cropped(to: bounds)
    }

    /// Scales the mask to the frame, softens its edge, and pulls it slightly inward so the outline does not carry a rim
    /// of the old background. With `guide`, the camera picture, single strands of hair are cut out as well.
    static func refine(_ mask: CVPixelBuffer, for bounds: CGRect, guide: CIImage? = nil) -> CIImage {
        // No color management: mask values are amounts, not colors.
        let raw = CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()])
        let scaled = raw.transformed(
            by: CGAffineTransform(scaleX: bounds.width / raw.extent.width, y: bounds.height / raw.extent.height)
        )
        // Clamping first keeps a person cut off by the frame solid up to the border.
        let soft = scaled.clampedToExtent().applyingGaussianBlur(sigma: Double(bounds.height) * 0.003)
        if let guide, let fine = follow(guide, with: raw) {
            // The picture only decides near the edge. Inside, a pattern on the clothes would make holes, and outside,
            // noise would leave specks.
            let inside = CIFilter.maximumCompositing()
            inside.inputImage = stretch(fine, from: 0.3, to: 0.85)
            inside.backgroundImage = stretch(soft, from: 0.9, to: 0.98)
            let outside = CIFilter.minimumCompositing()
            outside.inputImage = inside.outputImage
            outside.backgroundImage = stretch(soft, from: 0.02, to: 0.12)
            if let result = outside.outputImage { return result.cropped(to: bounds) }
        }
        return stretch(soft, from: 0.25, to: 0.85).cropped(to: bounds)
    }

    /// A guided filter: enlarges the mask to the size of the picture and gives it the picture's fine structure. It only
    /// works with the mask in its own, smaller size.
    private static func follow(_ guide: CIImage, with mask: CIImage) -> CIImage? {
        // The filter wants an opaque gray picture; a mask has its values in the red channel only.
        let gray = CIFilter.colorMatrix()
        gray.inputImage = mask
        gray.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        gray.gVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        gray.bVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        gray.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        gray.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let filter = CIFilter(name: "CIGuidedFilter") else { return nil }
        filter.setValue(gray.outputImage?.cropped(to: mask.extent), forKey: kCIInputImageKey)
        filter.setValue(guide, forKey: "inputGuideImage")
        filter.setValue(2, forKey: kCIInputRadiusKey)
        // A smaller value shows more strands, but takes the noise of a dark room for detail.
        filter.setValue(0.001, forKey: "inputEpsilon")
        return filter.outputImage
    }

    /// Makes `low` and everything below it 0, and `high` and everything above it 1.
    private static func stretch(_ mask: CIImage, from low: Double, to high: Double) -> CIImage {
        let levels = CIFilter.colorMatrix()
        let gain = 1 / (high - low)
        levels.inputImage = mask
        levels.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        levels.gVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        levels.bVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        levels.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        levels.biasVector = CIVector(x: -low * gain, y: -low * gain, z: -low * gain, w: 1)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = levels.outputImage
        return clamp.outputImage ?? mask
    }

    /// Blurs the room without the person in it. A plain blur would smear skin, hair and clothes into a halo around the
    /// outline, so every pixel is weighted by how much it belongs to the room and the sum is normalized afterwards.
    private static func blurredRoom(_ camera: CIImage, person: CIImage, strength: Double, bounds: CGRect) -> CIImage {
        // Never quite zero: deep inside the person there is no room to sample, and dividing by zero would give black.
        let smallestWeight = 0.004
        let weight = CIFilter.colorMatrix()
        weight.inputImage = person
        weight.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        weight.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        weight.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        weight.aVector = CIVector(x: smallestWeight - 1, y: 0, z: 0, w: 0)
        weight.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let weightImage = weight.outputImage else { return camera }

        let weighted = CIFilter.sourceInCompositing()
        weighted.inputImage = camera
        weighted.backgroundImage = weightImage
        let sigma = min(max(strength, 0), 1) * Double(bounds.height) * 0.05
        return (weighted.outputImage ?? camera)
            .cropped(to: bounds)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .unpremultiplyingAlpha()
            .settingAlphaOne(in: bounds)
            .cropped(to: bounds)
    }

    /// The replacement picture at frame size, drawn once and kept until the picture or the frame size changes.
    private func backgroundImage(_ replacement: BackgroundReplacement, bounds: CGRect) -> CIImage {
        if let background, background.replacement == replacement, background.size == bounds.size {
            return background.image
        }
        let picture: CGImage? =
            switch replacement {
            case .color: nil
            case .image(let image): image.cgImage
            case .builtIn(let builtIn): builtIn.makeImage(width: Int(bounds.width), height: Int(bounds.height))
            }
        var image = CIImage(color: .black).cropped(to: bounds)
        if let picture, let buffer = PixelBuffers.make(width: Int(bounds.width), height: Int(bounds.height)) {
            PixelBuffers.draw(into: buffer) { context, rect in
                // Transparent parts of a picture must not let the room or the desktop through.
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(rect)
                context.interpolationQuality = .high
                let size = CGSize(width: picture.width, height: picture.height)
                context.draw(picture, in: PixelBuffers.aspectFill(size, in: rect))
            }
            image = CIImage(cvPixelBuffer: buffer)
        }
        background = (replacement, bounds.size, image)
        return image
    }
}
