import Foundation
import Vision
import CoreGraphics
import ImageIO

// cajunctl-ocr: OCR a PNG and print JSON array of text regions
// Usage: cajunctl-ocr <path-to-image.png>

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: cajunctl-ocr <image.png>\n", stderr)
    exit(1)
}

let path = CommandLine.arguments[1]
guard let imageData = FileManager.default.contents(atPath: path) as CFData?,
      let src = CGImageSourceCreateWithData(imageData, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fputs("Failed to load image: \(path)\n", stderr)
    exit(1)
}

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = true

let handler = VNImageRequestHandler(cgImage: cgImage)
try? handler.perform([request])

var results: [[String: Any]] = []
let imageWidth = CGFloat(cgImage.width)
let imageHeight = CGFloat(cgImage.height)

for observation in request.results ?? [] {
    guard let candidate = observation.topCandidates(1).first else { continue }
    let box = observation.boundingBox
    // VNBoundingBox is normalized (0-1), origin bottom-left — convert to top-left pixels
    let x = Int(box.minX * imageWidth)
    let y = Int((1 - box.maxY) * imageHeight)
    let w = Int(box.width * imageWidth)
    let h = Int(box.height * imageHeight)
    results.append([
        "text": candidate.string,
        "x": x, "y": y, "width": w, "height": h,
        "confidence": Double(candidate.confidence)
    ])
}

if let json = try? JSONSerialization.data(withJSONObject: results, options: .prettyPrinted),
   let str = String(data: json, encoding: .utf8) {
    print(str)
} else {
    print("[]")
}
