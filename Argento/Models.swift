import Foundation
import CoreGraphics

// MARK: - Impostazioni pellicola (motore "film")

struct FilmSettings: Equatable {
    var grain: Double          // 0...1
    var halation: Double       // 0...1
    var vignette: Double       // 0...1
    var microContrast: Double  // 0...1

    static let none = FilmSettings(grain: 0, halation: 0, vignette: 0, microContrast: 0)
}

// MARK: - Parametri colore/tono (diventano una LUT 3D)

struct ToneParams: Equatable {
    var contrast: Double = 0.2          // forza della curva a S
    var blackLift: Double = 0           // neri "sollevati" (effetto pellicola)
    var whiteRolloff: Double = 0.3      // spalla morbida sulle alte luci
    var saturation: Double = 1
    var highlightDesat: Double = 0.3    // desatura verso il bianco
    var warmth: Double = 0              // >0 caldo, <0 freddo
    var shadowTint: SIMD3<Double> = .zero
    var highlightTint: SIMD3<Double> = .zero
    var monochrome: Bool = false
    var monoMix: SIMD3<Double> = SIMD3(0.3, 0.59, 0.11)
}

struct Look: Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let tone: ToneParams
    let film: FilmSettings
}

enum Looks {
    static let zero = Look(
        id: "zero", name: "Zero",
        description: "Sviluppo neutro del RAW, nessun effetto. Il punto di partenza più fedele.",
        tone: ToneParams(contrast: 0.12, whiteRolloff: 0.2, saturation: 1.0, highlightDesat: 0.2),
        film: .none)

    static let terra = Look(
        id: "terra", name: "Terra",
        description: "Per paesaggi e città: contrasto pieno, colori profondi e ben separati.",
        tone: ToneParams(contrast: 0.45, blackLift: 0.01, whiteRolloff: 0.35, saturation: 1.15,
                         highlightDesat: 0.35, warmth: 0.1,
                         shadowTint: SIMD3(-0.012, 0.0, 0.02), highlightTint: SIMD3(0.02, 0.01, -0.012)),
        film: FilmSettings(grain: 0.15, halation: 0.15, vignette: 0.25, microContrast: 0.35))

    static let ritratto = Look(
        id: "ritratto", name: "Ritratto",
        description: "Per persone: contrasto sui medi, pelle calda e uniforme, luci morbide.",
        tone: ToneParams(contrast: 0.3, blackLift: 0.02, whiteRolloff: 0.5, saturation: 0.92,
                         highlightDesat: 0.6, warmth: 0.35,
                         shadowTint: SIMD3(0.01, 0.004, -0.004), highlightTint: SIMD3(0.015, 0.008, 0.0)),
        film: FilmSettings(grain: 0.12, halation: 0.25, vignette: 0.15, microContrast: 0.1))

    static let pesca = Look(
        id: "pesca", name: "Pesca",
        description: "Colore ricco, contrasto deciso, alte luci color pesca. Per scorci e tramonti.",
        tone: ToneParams(contrast: 0.38, blackLift: 0.015, whiteRolloff: 0.6, saturation: 1.12,
                         highlightDesat: 0.25, warmth: 0.2,
                         shadowTint: SIMD3(0.0, 0.005, 0.012), highlightTint: SIMD3(0.035, 0.016, 0.0)),
        film: FilmSettings(grain: 0.2, halation: 0.3, vignette: 0.2, microContrast: 0.2))

    static let zefiro = Look(
        id: "zefiro", name: "Zefiro",
        description: "Il più discreto: contrasto filmico leggero e toni neutri. Va bene ovunque.",
        tone: ToneParams(contrast: 0.25, blackLift: 0.015, whiteRolloff: 0.45, saturation: 1.0,
                         highlightDesat: 0.4),
        film: FilmSettings(grain: 0.12, halation: 0.1, vignette: 0.1, microContrast: 0.1))

    static let noir = Look(
        id: "noir", name: "Noir",
        description: "Bianco e nero pancromatico, contrasto medio e grana visibile.",
        tone: ToneParams(contrast: 0.42, whiteRolloff: 0.3, monochrome: true,
                         monoMix: SIMD3(0.25, 0.62, 0.13)),
        film: FilmSettings(grain: 0.35, halation: 0.0, vignette: 0.25, microContrast: 0.3))

    static let all: [Look] = [zero, terra, ritratto, pesca, zefiro, noir]
}

// MARK: - Formati e griglie

enum AspectRatio: String, CaseIterable, Identifiable {
    case r4x3 = "4:3"
    case r3x2 = "3:2"
    case r1x1 = "1:1"
    case r16x9 = "16:9"

    var id: String { rawValue }

    var longOverShort: CGFloat {
        switch self {
        case .r4x3: return 4.0 / 3.0
        case .r3x2: return 1.5
        case .r1x1: return 1.0
        case .r16x9: return 16.0 / 9.0
        }
    }

    /// Ritaglio centrato con questo formato, rispettando l'orientamento del rettangolo.
    func cropRect(for extent: CGRect) -> CGRect {
        let w = extent.width, h = extent.height
        guard w > 0, h > 0 else { return extent }
        let long = max(w, h), short = min(w, h)
        let native = long / short
        var newLong = long, newShort = short
        if longOverShort > native {
            newShort = long / longOverShort
        } else {
            newLong = short * longOverShort
        }
        let nw = w >= h ? newLong : newShort
        let nh = w >= h ? newShort : newLong
        return CGRect(x: extent.midX - nw / 2, y: extent.midY - nh / 2, width: nw, height: nh)
    }

    var next: AspectRatio {
        let all = AspectRatio.allCases
        let i = all.firstIndex(of: self) ?? 0
        return all[(i + 1) % all.count]
    }
}

enum GridMode: CaseIterable {
    case none, thirds, golden

    var next: GridMode {
        switch self {
        case .none: return .thirds
        case .thirds: return .golden
        case .golden: return .none
        }
    }
}

enum ProcessMode {
    case zero   // RAW Bayer sviluppato da Argento
    case apple  // elaborazione standard di Apple
}

enum ActiveControl {
    case none, iso, shutter, ev, focus, wb
}

/// Una foto appena scattata: il RAW (se c'è) o il file elaborato da Apple.
struct CapturedPhoto {
    let dng: Data?
    let processed: Data?
    let aspect: AspectRatio
    let lookOnProcessed: Bool
}
