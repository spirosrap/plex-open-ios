import Accelerate
import AVFoundation
import UIKit

/// Only the small PiP surface is composited. The inline player keeps its native video path.
final class PictureFrames {
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero
    private var lastText = ""
    private var overlay: CGImage?

    func make(_ source: CVPixelBuffer, text: String, time: CMTime) -> CMSampleBuffer? {
        let w = CVPixelBufferGetWidth(source), h = CVPixelBufferGetHeight(source)
        guard w > 0, h > 0, CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return nil }
        let scale = min(1, 720 / Double(max(w, h)))
        let width = max(2, Int(Double(w) * scale) & ~1)
        let height = max(2, Int(Double(h) * scale) & ~1)
        let target = CGSize(width: width, height: height)
        if target != size || pool == nil {
            size = target
            lastText = ""
            overlay = nil
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
        }
        var pixelBuffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer, draw(source, into: pixelBuffer, text: text) else { return nil }
        var format: CMVideoFormatDescription?
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                    formatDescriptionOut: &format) == noErr, let format,
              CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                    formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private func draw(_ source: CVPixelBuffer, into target: CVPixelBuffer, text: String) -> Bool {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(target, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        func buffer(_ pixels: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddress(pixels),
                          height: vImagePixelCount(CVPixelBufferGetHeight(pixels)),
                          width: vImagePixelCount(CVPixelBufferGetWidth(pixels)),
                          rowBytes: CVPixelBufferGetBytesPerRow(pixels))
        }
        var input = buffer(source), output = buffer(target)
        guard input.data != nil, output.data != nil,
              vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
        if text != lastText {
            lastText = text
            overlay = text.isEmpty ? nil : caption(text)
        }
        if let overlay, let context = CGContext(data: output.data, width: Int(output.width), height: Int(output.height),
                bitsPerComponent: 8, bytesPerRow: output.rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) {
            context.draw(overlay, in: CGRect(x: (size.width - CGFloat(overlay.width)) / 2, y: size.height * 0.06,
                                             width: CGFloat(overlay.width), height: CGFloat(overlay.height)))
        }
        return true
    }

    private func caption(_ text: String) -> CGImage? {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let font = UIFont.systemFont(ofSize: max(10, min(size.width * 0.043, size.height * 0.083)), weight: .semibold)
        let value = NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: UIColor.white
        ])
        let bounds = value.boundingRect(with: CGSize(width: size.width * 0.9, height: size.height * 0.8),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).integral
        let frame = CGRect(x: 0, y: 0, width: bounds.width + 16, height: bounds.height + 8)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: frame.size, format: format).image { _ in
            UIColor.black.withAlphaComponent(0.82).setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: 5).fill()
            value.draw(with: frame.insetBy(dx: 8, dy: 4), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }.cgImage
    }
}
