import SwiftUI

struct CameraView: View {
    @StateObject private var cam = CameraController()
    @State private var showLooks = false
    @State private var showEditor = false
    @State private var dragStartEV: Double?
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let previewH = min(w * 4 / 3, max(geo.size.height - 210, w))
            VStack(spacing: 0) {
                TopBar(cam: cam)
                    .frame(height: 50)

                ZStack(alignment: .bottom) {
                    MetalPreview(renderer: cam.renderer)
                    FrameOverlay(cam: cam)
                    if cam.activeControl != .none {
                        ControlPanel(cam: cam)
                            .padding(10)
                    }
                }
                .frame(width: w, height: previewH)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { loc in
                    if cam.activeControl != .none {
                        cam.activeControl = .none
                        return
                    }
                    cam.focus(at: CGPoint(x: loc.x / w, y: loc.y / previewH))
                }
                .gesture(
                    DragGesture(minimumDistance: 20)
                        .onChanged { v in
                            guard !cam.manualExposure else { return }
                            if dragStartEV == nil { dragStartEV = cam.ev }
                            let value = (dragStartEV ?? 0) - Double(v.translation.height) / 150
                            cam.ev = (min(max(value, -3), 3) * 10).rounded() / 10
                        }
                        .onEnded { _ in dragStartEV = nil }
                )

                ToolRow(cam: cam)
                    .frame(height: 50)

                Spacer(minLength: 0)

                BottomBar(cam: cam, showLooks: $showLooks, showEditor: $showEditor)
                    .padding(.bottom, 10)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear { cam.start() }
        .onReceive(timer) { _ in cam.refreshReadout() }
        .sheet(isPresented: $showLooks) {
            LookPicker(selected: $cam.look, mode: $cam.processMode, rawSupported: cam.rawSupported)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showEditor) {
            if let c = cam.lastCapture {
                EditorView(capture: c, initialLook: cam.look)
            }
        }
        .overlay {
            if cam.authChecked && !cam.authorized {
                PermissionView()
            }
        }
    }
}

// MARK: - Barra in alto: istogramma, letture, AUTO/MAN

struct TopBar: View {
    @ObservedObject var cam: CameraController

    var body: some View {
        HStack(spacing: 8) {
            HistogramView(values: cam.histogram)
                .frame(width: 64, height: 28)
            Spacer(minLength: 4)
            ReadoutButton(title: "ISO",
                          value: "\(Int(cam.manualExposure ? cam.iso : Double(cam.readoutISO)))",
                          highlighted: cam.manualExposure,
                          active: cam.activeControl == .iso) { cam.toggleControl(.iso) }
            ReadoutButton(title: "S",
                          value: CameraController.formatShutter(cam.manualExposure ? cam.currentShutter : cam.readoutShutter),
                          highlighted: cam.manualExposure,
                          active: cam.activeControl == .shutter) { cam.toggleControl(.shutter) }
            ReadoutButton(title: "EV",
                          value: cam.manualExposure ? "—" : String(format: "%+.1f", cam.ev),
                          highlighted: !cam.manualExposure && abs(cam.ev) > 0.01,
                          active: cam.activeControl == .ev) { cam.toggleControl(.ev) }
            Spacer(minLength: 4)
            Button {
                cam.toggleExposureMode()
            } label: {
                Text(cam.manualExposure ? "MAN" : "AUTO")
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(cam.manualExposure ? Color.yellow : Color.white.opacity(0.15))
                    .foregroundColor(cam.manualExposure ? .black : .white)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 12)
    }
}

struct ReadoutButton: View {
    let title: String
    let value: String
    let highlighted: Bool
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(highlighted ? .yellow : .white)
            }
            .frame(minWidth: 50)
            .padding(.vertical, 3)
            .background(active ? Color.white.opacity(0.18) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct HistogramView: View {
    let values: [Float]

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in values.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                p.addLine(to: CGPoint(x: x, y: size.height * (1 - CGFloat(v))))
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.closeSubpath()
            ctx.fill(p, with: .color(.white.opacity(0.75)))
        }
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Sovrapposizioni sul mirino

struct FrameOverlay: View {
    @ObservedObject var cam: CameraController

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let crop = cam.aspect.cropRect(for: full)
            ZStack {
                Path { p in
                    p.addRect(full)
                    p.addRect(crop)
                }
                .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))

                GridShape(mode: cam.grid, rect: crop)
                    .stroke(Color.white.opacity(0.35), lineWidth: 0.7)

                if let fp = cam.focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 70, height: 70)
                        .position(x: fp.x * geo.size.width, y: fp.y * geo.size.height)
                }

                if cam.isSaving {
                    ProgressView()
                        .tint(.white)
                        .position(x: geo.size.width - 26, y: 26)
                }

                if let t = cam.toast {
                    Text(t)
                        .font(.footnote.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .position(x: geo.size.width / 2, y: 30)
                }

                if cam.peaking {
                    Text("PEAKING")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.red)
                        .position(x: 40, y: 18)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct GridShape: Shape {
    let mode: GridMode
    let rect: CGRect

    func path(in _: CGRect) -> Path {
        var p = Path()
        let fractions: [CGFloat]
        switch mode {
        case .none: return p
        case .thirds: fractions = [1.0 / 3.0, 2.0 / 3.0]
        case .golden: fractions = [0.382, 0.618]
        }
        for f in fractions {
            let x = rect.minX + rect.width * f
            p.move(to: CGPoint(x: x, y: rect.minY))
            p.addLine(to: CGPoint(x: x, y: rect.maxY))
            let y = rect.minY + rect.height * f
            p.move(to: CGPoint(x: rect.minX, y: y))
            p.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return p
    }
}

// MARK: - Pannello del controllo attivo

struct ControlPanel: View {
    @ObservedObject var cam: CameraController

    private var title: String {
        switch cam.activeControl {
        case .iso: return "ISO"
        case .shutter: return "Tempo di scatto"
        case .ev: return "Compensazione esposizione"
        case .focus: return "Messa a fuoco  (vicino ← → infinito)"
        case .wb: return "Bilanciamento del bianco"
        case .none: return ""
        }
    }

    private var valueText: String {
        switch cam.activeControl {
        case .iso: return "\(Int(cam.iso))"
        case .shutter: return CameraController.formatShutter(cam.currentShutter)
        case .ev: return String(format: "%+.1f", cam.ev)
        case .focus: return cam.manualFocus ? String(format: "%.2f", cam.lensPosition) : "AF"
        case .wb: return cam.autoWB ? "AWB" : "\(Int(cam.temperature)) K"
        case .none: return ""
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).font(.caption.bold())
                Spacer()
                Text(valueText).font(.caption.monospacedDigit())
                Button("AUTO") { cam.resetActiveControl() }
                    .font(.caption.bold())
                    .foregroundColor(.yellow)
                    .padding(.leading, 6)
            }
            slider
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .foregroundColor(.white)
    }

    @ViewBuilder
    private var slider: some View {
        switch cam.activeControl {
        case .iso:
            Slider(value: $cam.iso, in: cam.minISO...max(cam.maxISO, cam.minISO + 1))
                .tint(.yellow)
        case .shutter:
            Slider(value: $cam.shutterIndex,
                   in: 0...Double(max(cam.shutterOptions.count - 1, 1)), step: 1)
                .tint(.yellow)
        case .ev:
            Slider(value: $cam.ev, in: -3...3, step: 0.1)
                .tint(.yellow)
        case .focus:
            Slider(value: Binding(get: { cam.lensPosition },
                                  set: { v in
                                      if !cam.manualFocus { cam.manualFocus = true }
                                      cam.lensPosition = v
                                  }), in: 0...1)
                .tint(.yellow)
        case .wb:
            Slider(value: Binding(get: { cam.temperature },
                                  set: { v in
                                      if cam.autoWB { cam.autoWB = false }
                                      cam.temperature = v
                                  }), in: 2500...9000, step: 50)
                .tint(.yellow)
        case .none:
            EmptyView()
        }
    }
}

// MARK: - Strumenti sotto il mirino

struct ToolRow: View {
    @ObservedObject var cam: CameraController

    var body: some View {
        HStack(spacing: 8) {
            ToolButton(text: cam.aspect.rawValue, active: cam.aspect != .r4x3) {
                cam.aspect = cam.aspect.next
            }
            ToolButton(text: "GRID", active: cam.grid != .none) {
                cam.grid = cam.grid.next
            }
            ToolButton(text: cam.manualFocus ? "MF" : "AF",
                       active: cam.manualFocus || cam.activeControl == .focus) {
                cam.toggleControl(.focus)
            }
            ToolButton(text: "PEAK", active: cam.peaking) {
                cam.peaking.toggle()
            }
            ToolButton(text: "WB", active: !cam.autoWB || cam.activeControl == .wb) {
                cam.toggleControl(.wb)
            }
            ToolButton(text: formatLabel, active: cam.processMode == .zero && cam.rawSupported) {
                cam.processMode = cam.processMode == .zero ? .apple : .zero
            }
        }
        .padding(.horizontal, 10)
    }

    private var formatLabel: String {
        switch cam.processMode {
        case .zero: return cam.rawSupported ? "RAW" : "HEIC"
        case .apple: return "APPLE"
        }
    }
}

struct ToolButton: View {
    let text: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(active ? Color.yellow : Color.white.opacity(0.12))
                .foregroundColor(active ? .black : .white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Barra in basso: lenti, miniatura, otturatore, Look

struct BottomBar: View {
    @ObservedObject var cam: CameraController
    @Binding var showLooks: Bool
    @Binding var showEditor: Bool

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                ForEach(cam.lenses) { lens in
                    Button {
                        cam.selectLens(lens)
                    } label: {
                        Text(lens.label)
                            .font(.system(size: 13, weight: .bold))
                            .frame(minWidth: 44, minHeight: 30)
                            .background(lens.id == cam.currentLensID ? Color.yellow : Color.white.opacity(0.12))
                            .foregroundColor(lens.id == cam.currentLensID ? .black : .white)
                            .clipShape(Capsule())
                    }
                }
            }

            HStack {
                Button {
                    if cam.lastCapture != nil { showEditor = true }
                } label: {
                    Group {
                        if let thumb = cam.lastThumbnail {
                            Image(uiImage: thumb).resizable().scaledToFill()
                        } else {
                            Color.white.opacity(0.1)
                        }
                    }
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.3), lineWidth: 1))
                }

                Spacer()

                Button {
                    cam.capture()
                } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                        Circle().fill(cam.isSaving ? Color.gray : Color.white).frame(width: 62, height: 62)
                    }
                }
                .disabled(cam.isSaving)

                Spacer()

                Button {
                    showLooks = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "camera.filters").font(.system(size: 20))
                        Text(cam.processMode == .zero ? cam.look.name : "Apple")
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(width: 54, height: 54)
                    .foregroundColor(.white)
                    .background(Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - Scelta del Look

struct LookPicker: View {
    @Binding var selected: Look
    @Binding var mode: ProcessMode
    let rawSupported: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Elaborazione", selection: $mode) {
                        Text("Argento (RAW)").tag(ProcessMode.zero)
                        Text("Apple").tag(ProcessMode.apple)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(mode == .zero
                         ? (rawSupported
                            ? "Un solo scatto RAW, sviluppato senza AI né HDR. Salva JPG + DNG."
                            : "Questa lente non offre RAW: il Look viene applicato al file di Apple.")
                         : "Elaborazione standard dell'iPhone, senza Look.")
                }

                Section("Look") {
                    ForEach(Looks.all) { look in
                        Button {
                            selected = look
                            mode = .zero
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(look.name).font(.headline)
                                    Text(look.description)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if look.id == selected.id && mode == .zero {
                                    Image(systemName: "checkmark").foregroundColor(.yellow)
                                }
                            }
                        }
                        .foregroundColor(.primary)
                    }
                }
            }
            .navigationTitle("Look")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }
}

struct PermissionView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text("Serve l'accesso alla fotocamera")
                .font(.headline)
            Text("Attivalo in Impostazioni › Argento.")
                .foregroundStyle(.secondary)
            Button("Apri Impostazioni") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .foregroundColor(.black)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
