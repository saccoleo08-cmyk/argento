import SwiftUI

/// Evita di accodare render vecchi mentre si muovono i cursori.
final class RenderGate {
    private var current = 0
    private let lock = NSLock()

    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        current += 1
        return current
    }

    func isCurrent(_ n: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return n == current
    }
}

private let editorQueue = DispatchQueue(label: "argento.editor", qos: .userInitiated)

/// Photo Lab: risviluppa il RAW dell'ultimo scatto con un altro Look, esposizione e pellicola.
struct EditorView: View {
    let capture: CapturedPhoto
    @Environment(\.dismiss) private var dismiss
    @State private var look: Look
    @State private var film: FilmSettings
    @State private var exposure: Double = 0
    @State private var preview: UIImage?
    @State private var tab = 0
    @State private var saving = false
    @State private var message: String?
    @State private var gate = RenderGate()

    init(capture: CapturedPhoto, initialLook: Look) {
        self.capture = capture
        _look = State(initialValue: initialLook)
        _film = State(initialValue: initialLook.film)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Chiudi") { dismiss() }
                Spacer()
                Text("Photo Lab").font(.headline)
                Spacer()
                Button(saving ? "Salvo…" : "Salva") { save() }
                    .bold()
                    .disabled(saving)
            }
            .padding(.horizontal)
            .foregroundColor(.white)

            ZStack {
                if let preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
                if let message {
                    Text(message)
                        .font(.footnote.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Picker("", selection: $tab) {
                Text("Look").tag(0)
                Text("Esposizione").tag(1)
                Text("Pellicola").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            Group {
                switch tab {
                case 0:
                    lookStrip
                case 1:
                    VStack(spacing: 8) {
                        sliderRow("Esposizione", value: $exposure, range: -3...3, format: "%+.1f EV")
                        if capture.dng == nil {
                            Text("Foto non RAW: l'esposizione agisce sul file già elaborato.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                default:
                    ScrollView {
                        VStack(spacing: 10) {
                            sliderRow("Grana", value: $film.grain, range: 0...1, format: "%.2f")
                            sliderRow("Halation", value: $film.halation, range: 0...1, format: "%.2f")
                            sliderRow("Vignettatura", value: $film.vignette, range: 0...1, format: "%.2f")
                            sliderRow("Micro contrasto", value: $film.microContrast, range: 0...1, format: "%.2f")
                        }
                    }
                }
            }
            .frame(height: 160)
            .padding(.horizontal)
        }
        .padding(.vertical)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { render() }
        .onChange(of: look) { _, newLook in
            film = newLook.film
            render()
        }
        .onChange(of: film) { _, _ in render() }
        .onChange(of: exposure) { _, _ in render() }
    }

    private var lookStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Looks.all) { l in
                    Button {
                        look = l
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l.name).font(.subheadline.bold())
                            Text(l.description)
                                .font(.caption2)
                                .lineLimit(4)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(width: 130, height: 130, alignment: .topLeading)
                        .background(l.id == look.id ? Color.yellow : Color.white.opacity(0.1))
                        .foregroundColor(l.id == look.id ? .black : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption.bold())
                Spacer()
                Text(String(format: format, value.wrappedValue)).font(.caption.monospacedDigit())
            }
            Slider(value: value, in: range).tint(.yellow)
        }
        .foregroundColor(.white)
    }

    private func render() {
        let n = gate.next()
        let gate = self.gate
        let settings = DevelopSettings(look: look, film: film, exposure: exposure, applyLook: true)
        let cap = capture
        editorQueue.async {
            guard gate.isCurrent(n) else { return }
            let img = Developer.develop(cap, settings: settings, scale: 0.4)
                .flatMap { Developer.uiImage($0, maxSide: 1600) }
            DispatchQueue.main.async {
                if gate.isCurrent(n), let img { preview = img }
            }
        }
    }

    private func save() {
        saving = true
        let settings = DevelopSettings(look: look, film: film, exposure: exposure, applyLook: true)
        let cap = capture
        editorQueue.async {
            guard let img = Developer.develop(cap, settings: settings, scale: 1),
                  let jpeg = Developer.jpegData(img, metadataFrom: cap.dng ?? cap.processed) else {
                DispatchQueue.main.async {
                    saving = false
                    flash("Errore nello sviluppo")
                }
                return
            }
            PhotoSaver.save(photo: jpeg, uti: "public.jpeg", dng: cap.dng) { result in
                DispatchQueue.main.async {
                    saving = false
                    switch result {
                    case .paired, .single: flash("Salvata nel Rullino")
                    case .separate(let reason): flash("Salvata (RAW a parte – \(reason))")
                    case .failed(let reason): flash("Errore – \(reason)")
                    }
                }
            }
        }
    }

    private func flash(_ text: String) {
        message = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if message == text { message = nil }
        }
    }
}
