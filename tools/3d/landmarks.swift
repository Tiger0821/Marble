// usage: swift landmarks.swift <image>... → JSON {path: {"box":[x,y,w,h], "points":[[x,y],...]}} in pixels, top-left origin
import Foundation
import Vision
import ImageIO

var out: [String: Any] = [:]
for path in CommandLine.arguments.dropFirst() {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { out[path] = NSNull(); continue }
    let W = Double(img.width), H = Double(img.height)
    let req = VNDetectFaceLandmarksRequest()
    req.constellation = .constellation76Points
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    guard let face = (req.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width }),
          let all = face.landmarks?.allPoints else { out[path] = NSNull(); continue }
    let pts = all.pointsInImage(imageSize: CGSize(width: W, height: H)).map { [Double($0.x), H - Double($0.y)] }
    let b = face.boundingBox
    out[path] = ["box": [b.minX * W, (1 - b.maxY) * H, b.width * W, b.height * H],
                 "points": pts, "confidence": Double(face.confidence)]
}
let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
FileHandle.standardOutput.write(data)
