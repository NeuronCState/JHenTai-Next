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

    private static let lutHeaderMagic = Data("IAD3DLUT".utf8)
    private static let lutHeaderSize = 24

    /// Parses basis 3D LUT float payload from `data`.
    /// Supports both the 24-byte `IAD3DLUT` headered binary format
    /// (`magic[8], version u32, dimension u32, basisCount u32, reserved u32`)
    /// and headerless raw little-endian Float32 payloads.
    public static func parseBasisLuts(
        from data: Data,
        expectedDimension: Int = lutDimension,
        expectedBasisCount: Int = basisCount
    ) -> [Float]? {
        guard expectedDimension >= 2, expectedBasisCount >= 1 else { return nil }
        let entries = expectedDimension * expectedDimension * expectedDimension
        let expectedFloatCount = expectedBasisCount * 3 * entries
        let expectedPayloadBytes = expectedFloatCount * MemoryLayout<Float>.stride

        let payloadOffset: Int
        if data.count >= lutHeaderSize, data.prefix(lutHeaderMagic.count) == lutHeaderMagic {
            func readLEUint32(at offset: Int) -> UInt32 {
                var value: UInt32 = 0
                _ = withUnsafeMutableBytes(of: &value) { dest in
                    data.copyBytes(to: dest, from: (data.startIndex + offset)..<(data.startIndex + offset + 4))
                }
                return UInt32(littleEndian: value)
            }
            let dimension = Int(readLEUint32(at: 12))
            let basisCount = Int(readLEUint32(at: 16))
            guard dimension == expectedDimension, basisCount == expectedBasisCount else {
                return nil
            }
            payloadOffset = lutHeaderSize
        } else {
            payloadOffset = 0
        }

        guard data.count >= payloadOffset + expectedPayloadBytes else { return nil }
        var floats = [Float](repeating: 0, count: expectedFloatCount)
        let start = data.startIndex + payloadOffset
        let end = start + expectedPayloadBytes
        floats.withUnsafeMutableBytes { dest in
            _ = data.copyBytes(to: dest, from: start..<end)
        }
        return floats
    }

    private static let edrKernel: CIColorKernel? = CIColorKernel(source: """
        kernel vec4 luminanceLockedEDR(__sample s) {
            vec3 rgb = max(s.rgb, vec3(0.0));
            float y = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
            if (y <= 1e-5) {
                return vec4(rgb, s.a);
            }
            // Gentle shadow toe lift without raising pure black.
            float shadowWeight = smoothstep(0.14, 0.0, y) * smoothstep(0.0, 0.02, y);
            float yShadow = y + 0.035 * shadowWeight;
            // Smooth specular highlight expansion into EDR headroom (1.0 -> ~1.75).
            float t = clamp((y - 0.75) / 0.25, 0.0, 1.0);
            float highlightSmooth = t * t * (3.0 - 2.0 * t);
            float yHdr = yShadow + 0.75 * highlightSmooth * y;
            float scale = yHdr / y;
            return vec4(rgb * scale, s.a);
        }
    """)

    /// Pure CPU mirror of `edrKernel` for deterministic unit testing.
    public static func luminanceLockedEDRScale(luminance y: Float) -> Float {
        guard y.isFinite, y > 1e-5 else { return 1.0 }
        func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
            let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
            return t * t * (3.0 - 2.0 * t)
        }
        let shadowWeight = smoothstep(0.14, 0.0, y) * smoothstep(0.0, 0.02, y)
        let yShadow = y + 0.035 * shadowWeight
        let t = min(1.0, max(0.0, (y - 0.75) / 0.25))
        let highlightSmooth = t * t * (3.0 - 2.0 * t)
        let yHdr = yShadow + 0.75 * highlightSmooth * y
        return yHdr / y
    }

    /// Blends 3 basis 33³ LUTs (`[basis][channel][b][g][r]`) using classifier weights,
    /// mixes with an identity LUT by `strength`, and outputs RGBA Float32 cube data
    /// compatible with `CIColorCubeWithColorSpace` (R fastest, B slowest).
    public static func buildColorCubeData(
        basisLuts: [Float],
        weights: [Double],
        dimension: Int = lutDimension,
        strength: Float = 0.45
    ) -> Data? {
        guard dimension >= 2,
              weights.count >= basisCount,
              weights.prefix(basisCount).allSatisfy(\.isFinite) else {
            return nil
        }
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

        if applyCoreImageEDR,
           let kernel = Self.edrKernel,
           let output = kernel.apply(extent: ci.extent, arguments: [ci]) {
            ci = output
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
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let floats = Self.parseBasisLuts(from: data) else {
            return nil
        }
        cachedLutsPath = path
        cachedBasisLuts = floats
        return floats
    }
}
