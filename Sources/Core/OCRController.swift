import Foundation
import Vision
import AppKit

struct OCRElement: Codable, Sendable {
    let text: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let confidence: Float
}

final class OCRController: Sendable {
    static func devicePointSize(imageData: Data) -> (width: Int, height: Int) {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return (393, 852)
        }
        let w = cgImage.width
        let h = cgImage.height
        let scale = w > 1100 ? 3 : (w > 800 ? 2 : 1)
        return (w / scale, h / scale)
    }

    // Run Vision OCR on PNG data, return elements in device logical coordinates.
    // The PIXEL dimensions of the screenshot are read from the image itself.
    // deviceWidth/deviceHeight are the LOGICAL point dimensions of the TARGET
    // device being OCR'd — never the currently-selected device's size.
    func recognize(imageData: Data, deviceWidth: Int, deviceHeight: Int) async throws -> [OCRElement] {
        // Use CGImageSource (thread-safe) instead of NSImage (AppKit, main-thread only)
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return []
        }
        let pixelW = cgImage.width
        let pixelH = cgImage.height
        let scaleX = Double(deviceWidth) / Double(pixelW)
        let scaleY = Double(deviceHeight) / Double(pixelH)
        
        // Use a flag to prevent double-resume: completion handler and catch block are mutually
        // exclusive ONLY if perform() doesn't throw after the handler fires, which Vision guarantees.
        // But guard explicitly to be safe.
        return try await withCheckedThrowingContinuation { cont in
            nonisolated(unsafe) var resumed = false
            let request = VNRecognizeTextRequest { req, err in
                guard !resumed else { return }
                resumed = true
                if let err = err { cont.resume(throwing: err); return }
                let observations = req.results as? [VNRecognizedTextObservation] ?? []
                var elements: [OCRElement] = []
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let bbox = obs.boundingBox
                    let x = Int(bbox.minX * Double(pixelW) * scaleX)
                    let y = Int((1 - bbox.maxY) * Double(pixelH) * scaleY)
                    let w = Int(bbox.width * Double(pixelW) * scaleX)
                    let h = Int(bbox.height * Double(pixelH) * scaleY)
                    // Skip NaN/Inf confidence which would break JSONEncoder
                    let confidence = candidate.confidence.isFinite ? candidate.confidence : 0
                    elements.append(OCRElement(text: candidate.string, x: x, y: y,
                                               width: w, height: h, confidence: confidence))
                }
                cont.resume(returning: elements)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do { try handler.perform([request]) }
            catch {
                if !resumed { resumed = true; cont.resume(throwing: error) }
            }
        }
    }

    // Convenience: accepts the target device's logical size directly instead of
    // requiring the two separate width/height arguments.
    func recognize(imageData: Data, deviceSize: (width: Int, height: Int)) async throws -> [OCRElement] {
        try await recognize(imageData: imageData, deviceWidth: deviceSize.width, deviceHeight: deviceSize.height)
    }
}
