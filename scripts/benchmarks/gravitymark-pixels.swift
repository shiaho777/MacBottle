import CoreGraphics
import Foundation
import ImageIO

struct Comparison: Encodable {
    let run: String
    let meanAbsoluteDifference: Double
    let peakAbsoluteDifference: Double
}

let light = CommandLine.arguments.dropFirst().first == "--light"
let width = light ? 640 : 1280
let height = light ? 360 : 720
let step = width / 32

func blocks(_ file: URL) throws -> [Double] {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
          frame.width == width, frame.height == height,
          let space = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
    }
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    try rgba.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileReadUnknown)
        }
        context.draw(frame, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    var values = [Double]()
    for row in stride(from: 0, to: height, by: step) {
        for column in stride(from: 0, to: width, by: step) where column < 12 * step || column >= 20 * step {
            for channel in 0..<3 {
                var sum = 0
                for y in row..<(row + step) {
                    for x in column..<(column + step) {
                        sum += Int(rgba[(y * width + x) * 4 + channel])
                    }
                }
                values.append(Double(sum) / Double(step * step))
            }
        }
    }
    return values
}

let folders = CommandLine.arguments.dropFirst(light ? 2 : 1).map { URL(fileURLWithPath: $0) }
guard let first = folders.first, folders.count > 1 else {
    FileHandle.standardError.write(Data("Usage: swift gravitymark-pixels.swift [--light] reference run [run ...]\n".utf8))
    exit(2)
}
do {
    let reference = try blocks(first.appendingPathComponent("shot.png"))
    let results = try folders.dropFirst().map { folder in
        let image = try blocks(folder.appendingPathComponent("shot.png"))
        let errors = zip(reference, image).map { abs($0 - $1) }
        return Comparison(run: folder.lastPathComponent, meanAbsoluteDifference: errors.reduce(0, +) / Double(errors.count),
                          peakAbsoluteDifference: errors.max() ?? 0)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(results))
    FileHandle.standardOutput.write(Data("\n".utf8))
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
