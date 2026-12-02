import Foundation
import CoreImage

// MARK: - Costruzione della LUT 3D di ogni Look

enum LUTBuilder {
    static let size = 33

    /// LUT finale del Look: prima la simulazione di pellicola (se c'è), poi la curva `tone`.
    static func build(_ look: Look) -> Data {
        let n = size
        let film = look.lutFile.flatMap(loadFilm)
        var data = [Float](repeating: 0, count: n * n * n * 4)
        var idx = 0
        var p = 0
        // Ordine richiesto da Core Image: il rosso varia più velocemente, poi verde, poi blu.
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    var input = SIMD3<Double>(Double(ri) / Double(n - 1),
                                              Double(gi) / Double(n - 1),
                                              Double(bi) / Double(n - 1))
                    if let film {
                        input = SIMD3<Double>(Double(film[p * 3]), Double(film[p * 3 + 1]), Double(film[p * 3 + 2]))
                    }
                    let o = transform(input, look.tone)
                    data[idx] = Float(o.x)
                    data[idx + 1] = Float(o.y)
                    data[idx + 2] = Float(o.z)
                    data[idx + 3] = 1
                    idx += 4
                    p += 1
                }
            }
        }
        return data.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Legge un file .lut: 33×33×33 colori RGB a 16 bit (little endian), rosso più veloce.
    private static func loadFilm(_ name: String) -> [Float]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "lut", subdirectory: "LUTs")
                ?? Bundle.main.url(forResource: name, withExtension: "lut"),
              let d = try? Data(contentsOf: url) else { return nil }
        let count = size * size * size * 3
        guard d.count == count * 2 else { return nil }
        var out = [Float](repeating: 0, count: count)
        d.withUnsafeBytes { raw in
            for i in 0..<count {
                let lo = UInt16(raw[i * 2]), hi = UInt16(raw[i * 2 + 1])
                out[i] = Float(lo | (hi << 8)) / 65535
            }
        }
        return out
    }

    private static func luma(_ c: SIMD3<Double>) -> Double {
        c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func sCurve(_ x: Double, _ contrast: Double) -> Double {
        let k = 1 + contrast * 1.2
        let xc = min(max(x, 0), 1)
        return xc < 0.5 ? 0.5 * pow(2 * xc, k) : 1 - 0.5 * pow(2 * (1 - xc), k)
    }

    private static func curve(_ x: Double, _ t: ToneParams) -> Double {
        var y = sCurve(x, t.contrast)
        if y > 0.8 { y = 0.8 + (y - 0.8) * (1 - 0.35 * t.whiteRolloff) }   // spalla
        y = t.blackLift + y * (1 - t.blackLift)                           // neri sollevati
        return y
    }

    private static func clamp01(_ v: Double) -> Double { min(max(v, 0), 1) }

    static func transform(_ input: SIMD3<Double>, _ t: ToneParams) -> SIMD3<Double> {
        var c = input
        if t.monochrome {
            let m = c.x * t.monoMix.x + c.y * t.monoMix.y + c.z * t.monoMix.z
            c = SIMD3<Double>(repeating: m)
        }
        // temperatura
        c.x *= 1 + t.warmth * 0.06
        c.z *= 1 - t.warmth * 0.06
        // curva tonale: soprattutto sulla luminanza (non sposta i colori),
        // con un 25% per canale per un leggero carattere "pellicola"
        let l0 = luma(c)
        let lumaCurved = c + SIMD3<Double>(repeating: curve(l0, t) - l0)
        let channelCurved = SIMD3<Double>(curve(c.x, t), curve(c.y, t), curve(c.z, t))
        c = lumaCurved * 0.75 + channelCurved * 0.25
        c = SIMD3<Double>(clamp01(c.x), clamp01(c.y), clamp01(c.z))
        let l = luma(c)
        // saturazione, ridotta verso il bianco
        if !t.monochrome {
            let sat = t.saturation * (1 - t.highlightDesat * smoothstep(0.65, 1.0, l))
            let grey = SIMD3<Double>(repeating: l)
            c = grey + (c - grey) * sat
        }
        // viraggio ombre / luci
        let sh = (1 - l) * (1 - l)
        let hl = l * l
        c += t.shadowTint * sh + t.highlightTint * hl
        return SIMD3<Double>(clamp01(c.x), clamp01(c.y), clamp01(c.z))
    }
}

// MARK: - Motore pellicola

final class FilmEngine {
    static let shared = FilmEngine()

    private var cache: [String: Data] = [:]
    private let lock = NSLock()
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private func cube(for look: Look) -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let d = cache[look.id] { return d }
        let d = LUTBuilder.build(look)
        cache[look.id] = d
        return d
    }

    /// Applica un Look completo. I parametri sono proporzionali alla dimensione dell'immagine,
    /// così anteprima e foto finale hanno lo stesso aspetto.
    func apply(look: Look, film: FilmSettings, to input: CIImage) -> CIImage {
        let extent = input.extent
        guard extent.width > 0, extent.height > 0, !extent.isInfinite else { return input }
        let ref = max(extent.width, extent.height)
        var img = input

        if film.microContrast > 0.001 {
            img = img.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: ref * 0.006,
                    kCIInputIntensityKey: film.microContrast * 0.5
                ])
                .cropped(to: extent)
        }

        if film.halation > 0.001 {
            img = halation(img, strength: film.halation, ref: ref, extent: extent)
        }

        if let f = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            kCIInputImageKey: img,
            "inputCubeDimension": LUTBuilder.size,
            "inputCubeData": cube(for: look),
            "inputColorSpace": srgb
        ]), let out = f.outputImage {
            img = out
        }

        if film.vignette > 0.001 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
                kCIInputRadiusKey: ref * 0.45,
                kCIInputIntensityKey: film.vignette * 0.9,
                "inputFalloff": 0.6
            ]).cropped(to: extent)
        }

        if film.grain > 0.001 {
            img = grain(img, amount: film.grain, ref: ref, extent: extent)
        }

        return img.cropped(to: extent)
    }

    /// Alone rossastro attorno alle luci forti (luce che rimbalza sul retro della pellicola).
    private func halation(_ img: CIImage, strength: Double, ref: CGFloat, extent: CGRect) -> CIImage {
        let s = CGFloat(strength) * 0.6
        let k: CGFloat = 4                         // solo le luci forti (≈ 0.75 lineare)
        let lr: CGFloat = 0.2126, lg: CGFloat = 0.7152, lb: CGFloat = 0.0722
        let tint: (CGFloat, CGFloat, CGFloat) = (1.0, 0.32, 0.12)
        func row(_ t: CGFloat) -> CIVector {
            CIVector(x: lr * k * t * s, y: lg * k * t * s, z: lb * k * t * s, w: 0)
        }
        let highlights = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row(tint.0),
            "inputGVector": row(tint.1),
            "inputBVector": row(tint.2),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: -(k - 1) * tint.0 * s,
                                        y: -(k - 1) * tint.1 * s,
                                        z: -(k - 1) * tint.2 * s,
                                        w: 1)
        ]).applyingFilter("CIColorClamp")

        let glow = highlights.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(ref * 0.008))
            .cropped(to: extent)

        // La somma raddoppierebbe anche l'alfa (1 + 1 = 2): i filtri successivi dividono
        // i colori per l'alfa e l'immagine si rompe. L'alone è solo luce: alfa di nuovo a 1.
        return glow.applyingFilter("CIAdditionCompositing", parameters: [
            kCIInputBackgroundImageKey: img
        ])
        .settingAlphaOne(in: extent)
    }

    /// Grana monocromatica, con dimensione proporzionale alla foto.
    private func grain(_ img: CIImage, amount: Double, ref: CGFloat, extent: CGRect) -> CIImage {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
        let size = max(1, ref / 2400)
        let a = CGFloat(amount * 0.3)
        // Il generatore ha anche un alfa casuale: va forzato a 1, altrimenti
        // la matrice colore divide per valori quasi nulli e crea puntini estremi.
        let noiseRect = CGRect(x: 0, y: 0, width: extent.width / size + 8, height: extent.height / size + 8)
        let opaqueNoise = noise.cropped(to: noiseRect).settingAlphaOne(in: noiseRect)
        let mono = opaqueNoise.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: a, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: a, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0.5 - a / 2, y: 0.5 - a / 2, z: 0.5 - a / 2, w: 1)
        ])
        .transformed(by: CGAffineTransform(scaleX: size, y: size))
        .applyingGaussianBlur(sigma: Double(size) * 0.5)
        .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        .cropped(to: extent)

        return mono.applyingFilter("CISoftLightBlendMode", parameters: [
            kCIInputBackgroundImageKey: img
        ])
    }
}

// MARK: - Focus peaking

enum Peaking {
    /// Colora di rosso i bordi nitidi dell'immagine sorgente sopra l'immagine base.
    static func overlay(source: CIImage, on base: CIImage) -> CIImage {
        let edges = source
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 3.0])
        let mask = edges.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 5, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 0.15, z: 0.1, w: -1.2)
        ])
        .applyingFilter("CIColorClamp")
        .cropped(to: base.extent)
        return mask.composited(over: base)
    }
}
