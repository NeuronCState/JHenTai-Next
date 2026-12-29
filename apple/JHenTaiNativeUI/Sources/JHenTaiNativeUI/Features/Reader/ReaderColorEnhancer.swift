import CoreGraphics
import CoreImage
import Foundation
#if canImport(Metal)
import Metal
#endif

/// Metal-backed Core Image color/tone enhancer supporting:
/// 1. Image-Adaptive 3D LUT (`CIColorCubeWithColorSpace` blending 3 basis 33³ LUTs)
/// 2. Core Image + EDR extended dynamic range highlight/shadow/vibrance enhancement
public final class ReaderColorEnhancer: @unchecked Sendable {
    public static let shared = ReaderColorEnhancer()
    public static let lutDimension = 33
    public static let basisCount = 3

    private let lock = NSLock()
    private let ciContext: CIContext
    private let imageCache = NSCache<NSString, CGImage>()
    private var cachedLutsPath: String?
    private var cachedBasisLuts: [Float]?

    private init() {
        let extendedSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        var options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
        ]
        if let extendedSpace {
            options[.workingColorSpace] = extendedSpace
        }
        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            ciContext = CIContext(options: options)
        }
        #else
        ciContext = CIContext(options: options)
        #endif
        imageCache.countLimit = 12
    }

    /// Blends 3 basis 33³ LUTs (`[basis][channel][b][g][r]`) using classifier weights,
    /// mixes with an identity LUT by `strength`, and outputs RGBA Float32 cube data
    /// compatible with `CIColorCubeWithColorSpace` (R fastest, B slowest).
    public static func buildColorCubeData(
        basisLuts: [Float],
        weights: [Double],
        dimension: Int = lutDimension,
        strength: Float = 0.85
    ) -> Data? {
        guard dimension >= 2, weights.count >= basisCount else { return nil }
        let entries = dimension * dimension * dimension
        let expectedBasisCount = basisCount * 3 * entries
        guard basisLuts.count >= expectedBasisCount else { return nil }

        let w0 = Float(weights[0])
        let w1 = Float(weights[1])
        let w2 = Float(weights[2])
        let invStrength = 1.0 - strength
        let denom = Float(dimension - 1)
        let lutStride = 3 * entries

        var cube = [Float](repeating: 0, count: entries * 4)
        for b in 0..<dimension {
            let idB = Float(b) / denom
            let bOffset = b * dimension * dimension
            for g in 0..<dimension {
                let idG = Float(g) / denom
                let gOffset = bOffset + g * dimension
                for r in 0..<dimension {
                    let idR = Float(r) / denom
                    let idx = gOffset + r

                    let rVal =
                        w0 * basisLuts[idx] +
                        w1 * basisLuts[lutStride + idx] +
                        w2 * basisLuts[lutStride * 2 + idx]
                    let gVal =
                        w0 * basisLuts[entries + idx] +
                        w1 * basisLuts[lutStride + entries + idx] +
                        w2 * basisLuts[lutStride * 2 + entries + idx]
                    let bVal =
                        w0 * basisLuts[entries * 2 + idx] +
                        w1 * basisLuts[lutStride + entries * 2 + idx] +
                        w2 * basisLuts[lutStride * 2 + entries * 2 + idx]

                    let dst = idx * 4
                    cube[dst] = min(1.0, max(0.0, invStrength * idR + strength * rVal))
                    cube[dst + 1] = min(1.0, max(0.0, invStrength * idG + strength * gVal))
                    cube[dst + 2] = min(1.0, max(0.0, invStrength * idB + strength * bVal))
                    cube[dst + 3] = 1.0
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public func enhance(
        cgImage: CGImage,
        cacheKey: String,
        apply3DLUT: Bool,
        lutPrediction: Adaptive3DLUTPredictionDTO?,
        applyCoreImageEDR: Bool
    ) -> CGImage {
        guard apply3DLUT || applyCoreImageEDR else { return cgImage }
        let nsKey = cacheKey as NSString
        if let cached = imageCache.object(forKey: nsKey) {
            return cached
        }

        var ci = CIImage(cgImage: cgImage)

        if apply3DLUT,
           let pred = lutPrediction,
           pred.ready,
           let weights = pred.weights,
           let lutsPath = pred.lutsPath,
           let basis = loadBasisLuts(from: lutsPath),
           let cubeData = Self.buildColorCubeData(basisLuts: basis, weights: weights),
           let cubeFilter = CIFilter(name: "CIColorCubeWithColorSpace") {
            cubeFilter.setValue(ci, forKey: kCIInputImageKey)
            cubeFilter.setValue(Self.lutDimension, forKey: "inputCubeDimension")
            cubeFilter.setValue(cubeData, forKey: "inputCubeData")
            cubeFilter.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
            if let output = cubeFilter.outputImage {
                ci = output
            }
        }

        if applyCoreImageEDR {
            if let highlightShadow = CIFilter(name: "CIHighlightShadowAdjust") {
                highlightShadow.setValue(ci, forKey: kCIInputImageKey)
                highlightShadow.setValue(0.92, forKey: "inputHighlightAmount")
                highlightShadow.setValue(0.14, forKey: "inputShadowAmount")
                if let output = highlightShadow.outputImage {
                    ci = output
                }
            }
            if let vibrance = CIFilter(name: "CIVibrance") {
                vibrance.setValue(ci, forKey: kCIInputImageKey)
                vibrance.setValue(0.15, forKey: "inputAmount")
                if let output = vibrance.outputImage {
                    ci = output
                }
            }
            // Push peak highlights gently above 1.0 in extended linear sRGB for EDR displays.
            if let exposure = CIFilter(name: "CIExposureAdjust") {
                exposure.setValue(ci, forKey: kCIInputImageKey)
                exposure.setValue(0.32, forKey: kCIInputEVKey)
                if let output = exposure.outputImage {
                    ci = output
                }
            }
        }

        let targetColorSpace: CGColorSpace?
        let targetFormat: CIFormat
        if applyCoreImageEDR {
            targetColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            targetFormat = .RGBAh
        } else {
            targetColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            targetFormat = .RGBA8
        }

        guard let space = targetColorSpace,
              let rendered = ciContext.createCGImage(
                ci,
                from: ci.extent,
                format: targetFormat,
                colorSpace: space
              ) else {
            return cgImage
        }
        imageCache.setObject(rendered, forKey: nsKey)
        return rendered
    }

    private func loadBasisLuts(from path: String) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        if cachedLutsPath == path, let cachedBasisLuts {
            return cachedBasisLuts
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        let floatCount = data.count / MemoryLayout<Float>.stride
        let expected = Self.basisCount * 3 * Self.lutDimension * Self.lutDimension * Self.lutDimension
        guard floatCount >= expected else { return nil }
        let floats: [Float] = data.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: Float.self)
            return Array(buffer.prefix(expected))
        }
        cachedLutsPath = path
        cachedBasisLuts = floats
        return floats
    }
}
