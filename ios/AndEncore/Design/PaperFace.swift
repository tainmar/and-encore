import AVFoundation
import SwiftUI
import UIKit

/// Portraits cut from coloured paper, for the drawings.
struct PaperFace: View {
    var look: Int

    static let count = 6

    var body: some View {
        Canvas { context, size in Self.draw(look, in: &context, size: size) }
            .aspectRatio(3 / 4, contentMode: .fit)
            .accessibilityHidden(true)
    }

    #if targetEnvironment(simulator)
    /// The simulator has no camera, so its clips are drawn: a portrait that comes closer.
    @MainActor
    static func film(_ look: Int, milliseconds: Int) async -> URL? {
        let renderer = ImageRenderer(content: PaperFace(look: look).frame(width: 1440, height: 1920))
        renderer.scale = 1
        guard let picture = renderer.cgImage else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let size = CGSize(width: 1080, height: 1920)
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mov) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        let count = milliseconds * 30 / 1000
        for index in 0..<count {
            while !input.isReadyForMoreMediaData, writer.status == .writing { try? await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { return nil }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
            )
            let zoom = 1 + 0.2 * CGFloat(index) / CGFloat(count)
            let (width, height) = (1440 * zoom, 1920 * zoom)
            context?.draw(picture, in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? file : nil
    }
    #endif

    private static func draw(_ look: Int, in context: inout GraphicsContext, size: CGSize) {
        let look = ((look % count) + count) % count
        // Fractions of the width across, of the height down...
        func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
            CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
        }
        func circle(_ x: Double, _ y: Double, _ radius: Double) -> Path {
            let r = radius * size.width
            return Path(ellipseIn: CGRect(x: x * size.width - r, y: y * size.height - r, width: 2 * r, height: 2 * r))
        }
        func polygon(_ points: [(Double, Double)]) -> Path {
            Path { $0.addLines(points.map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) }); $0.closeSubpath() }
        }

        let grounds: [Color] = [.playYellow, .chalk, .lensBlue, .frameRed, .chalk, .playYellow]
        let clothes: [Color] = [.frameRed, .lensBlue, .playYellow, .coal, .frameRed, .lensBlue]
        let skins: [Color] = [.chalk, .playYellow, .chalk, .chalk, .lensBlue, .chalk]
        let (skin, dark) = (skins[look], GraphicsContext.Shading.color(.coal))

        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(grounds[look]))
        // Shoulders grow from one picture to the next...
        let width = 0.5 + 0.1 * Double(look)
        context.fill(look.isMultiple(of: 2) ? Path(ellipseIn: box(0.5 - width / 2, 0.8, width, 0.6)) : Path(box(0.5 - width / 2, 0.84, width, 0.2)),
                     with: .color(clothes[look]))

        let head: Path = switch look {
        case 0: circle(0.5, 0.49, 0.34)
        case 1: circle(0.5, 0.48, 0.34)
        case 2: Path(box(0.2, 0.24, 0.6, 0.52))
        case 3: circle(0.5, 0.49, 0.36)
        case 4: Path(box(0.17, 0.22, 0.66, 0.56))
        default: Path(ellipseIn: box(0.17, 0.18, 0.66, 0.63))
        }
        if look == 1 { // Two buns.
            context.fill(circle(0.2, 0.26, 0.14), with: dark)
            context.fill(circle(0.8, 0.26, 0.14), with: dark)
        }
        context.fill(head, with: .color(skin))

        // Hair, cut from the head's own outline...
        var hair = context
        hair.clip(to: head)
        switch look {
        case 0: hair.fill(polygon([(0.38, 0.1), (0.62, 0.1), (0.5, 0.3)]), with: dark)
        case 1: hair.fill(Path(box(0, 0, 1, 0.31)), with: dark)
        case 2: hair.fill(polygon([(0.2, 0.2), (0.8, 0.2), (0.8, 0.36), (0.2, 0.27)]), with: dark)
        case 3: hair.fill(Path(box(0, 0, 0.5, 1)), with: dark)
        case 4: hair.fill(Path(box(0, 0, 1, 0.32)), with: .color(.playYellow))
        default: hair.fill(polygon([(0, 0), (1, 0), (1, 0.33), (0.5, 0.24), (0, 0.33)]), with: dark)
        }

        for (x, isLeft) in [(0.36, true), (0.64, false)] {
            let isOnDark = (look == 3 && isLeft) || look == 4
            context.fill(circle(x, 0.42, 0.055), with: isOnDark ? .color(.chalk) : dark)
        }
        context.fill(polygon([(0.5, 0.46), (0.57, 0.55), (0.5, 0.55)]), with: .color(look == 1 || look == 4 ? .frameRed : .playYellow))
        if look.isMultiple(of: 2) {
            var smile = context
            smile.clip(to: Path(box(0, 0.635, 1, 0.3)))
            smile.fill(circle(0.5, 0.635, 0.11), with: .color(look == 4 ? .chalk : .frameRed))
        } else {
            context.fill(Path(box(0.4, 0.63, 0.2, 0.03)), with: .color(look == 3 ? .frameRed : .coal))
        }
    }
}
