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
    /// Nome di un file .lut in LUTs/ (simulazione di pellicola misurata). Se c'è,
    /// viene applicato prima della curva `tone`.
    var lutFile: String? = nil
}

extension ToneParams {
    /// Nessuna modifica: la LUT pellicola fa già tutto.
    static let neutral = ToneParams(contrast: 0, blackLift: 0, whiteRolloff: 0, saturation: 1, highlightDesat: 0)
}

/// Le simulazioni di pellicola vengono dalla RawTherapee Film Simulation Collection
/// (Pat David e altri, licenza CC BY-SA 4.0). I nomi delle pellicole servono solo a indicare
/// a cosa si ispirano: nessun legame con Kodak o Fujifilm.
enum Looks {
    static let zero = Look(
        id: "zero", name: "Zero",
        description: "Sviluppo neutro del RAW, nessun effetto. Il punto di partenza più fedele.",
        tone: ToneParams(contrast: 0.12, whiteRolloff: 0.2, saturation: 1.0, highlightDesat: 0.2),
        film: .none)

    static let terra = Look(
        id: "terra", name: "Terra",
        description: "Paesaggi e città: colori intensi e contrasto pieno. Ispirato a Fuji Velvia 50.",
        tone: .neutral,
        film: FilmSettings(grain: 0.12, halation: 0.12, vignette: 0.2, microContrast: 0.3),
        lutFile: "terra")

    static let ritratto = Look(
        id: "ritratto", name: "Ritratto",
        description: "Persone: pelle naturale, toni morbidi e caldi. Ispirato a Kodak Portra 400.",
        tone: ToneParams(contrast: 0, blackLift: 0.01, whiteRolloff: 0.2, saturation: 1, highlightDesat: 0),
        film: FilmSettings(grain: 0.15, halation: 0.2, vignette: 0.12, microContrast: 0.1),
        lutFile: "ritratto")

    static let pesca = Look(
        id: "pesca", name: "Pesca",
        description: "Caldo, alte luci color pesca, per tramonti e luce dorata. Ispirato a Kodak Portra 800.",
        tone: .neutral,
        film: FilmSettings(grain: 0.22, halation: 0.25, vignette: 0.18, microContrast: 0.15),
        lutFile: "pesca")

    static let zefiro = Look(
        id: "zefiro", name: "Zefiro",
        description: "Il più discreto: colori fedeli con un tocco di pellicola. Ispirato a Fuji Superia Reala 100.",
        tone: .neutral,
        film: FilmSettings(grain: 0.1, halation: 0.08, vignette: 0.08, microContrast: 0.1),
        lutFile: "zefiro")

    static let diapo = Look(
        id: "diapo", name: "Diapo",
        description: "Rossi profondi, ombre fredde, sapore anni '60. Ispirato a Kodachrome 64.",
        tone: .neutral,
        film: FilmSettings(grain: 0.12, halation: 0.12, vignette: 0.2, microContrast: 0.25),
        lutFile: "diapo")

    static let noir = Look(
        id: "noir", name: "Noir",
        description: "Bianco e nero classico, contrastato e granuloso. Ispirato a Kodak Tri-X 400.",
        tone: .neutral,
        film: FilmSettings(grain: 0.35, halation: 0.0, vignette: 0.22, microContrast: 0.3),
        lutFile: "noir")

    /// Sviluppo grezzo, nessuna curva né effetto: serve come riferimento per calibrare i Look.
    static let base = Look(
        id: "base", name: "Base",
        description: "RAW sviluppato senza nessuna correzione. Serve per calibrare i Look.",
        tone: .neutral,
        film: .none)

    static let all: [Look] = [zero, terra, ritratto, pesca, zefiro, diapo, noir, base]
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
