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
    // Run Vision OCR on PNG data, return elements in device logical coordinates
    // imageWidth/imageHeight are the PIXEL dimensions of the screenshot
    // deviceWidth/deviceHeight are the LOGICAL point dimensions
    func recognize(imageData: Data, deviceWidth: Int, deviceHeight: Int) async throws -> [OCRElement] {
        guard let cgImage = NSImage(data: imageData)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        let pixelW = cgImage.width
        let pixelH = cgImage.height
        let scaleX = Double(deviceWidth) / Double(pixelW)
        let scaleY = Double(deviceHeight) / Double(pixelH)
        
        return try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { req, err in
                if let err = err { cont.resume(throwing: err); return }
                let observations = req.results as? [VNRecognizedTextObservation] ?? []
                var elements: [OCRElement] = []
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    // VNRecognizedTextObservation bbox is in normalized coords (0-1), bottom-left origin
                    let bbox = obs.boundingBox
                    // Convert to top-left origin, then to device logical coords
                    let x = Int(bbox.minX * Double(pixelW) * scaleX)
                    let y = Int((1 - bbox.maxY) * Double(pixelH) * scaleY)
                    let w = Int(bbox.width * Double(pixelW) * scaleX)
                    let h = Int(bbox.height * Double(pixelH) * scaleY)
                    elements.append(OCRElement(
                        text: candidate.string,
                        x: x, y: y,
                        width: w, height: h,
                        confidence: candidate.confidence
                    ))
                }
                cont.resume(returning: elements)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do { try handler.perform([request]) }
            catch { cont.resume(throwing: error) }
        }
    }
}
