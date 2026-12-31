import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Cabezal: ObservableObject { @Published var segundo = 0.0 }

@MainActor final class Editor: ObservableObject {
    static let shared = Editor()

    @Published private(set) var url: URL?
    @Published private(set) var duracion = 0.0
    @Published private(set) var picos: [Float] = []
    @Published private(set) var cargando = false
    @Published private(set) var sonando = false
    @Published private(set) var progreso: Double?
    @Published private(set) var comprimido = false
    @Published private(set) var guardado: URL?
    @Published private(set) var aviso: String?
    @Published var error: String?
    @Published private(set) var inicio = 0.0
    @Published private(set) var fin = 0.0
    @Published var fadeEntrada = 0.0 { didSet { if fadeEntrada != oldValue { cambio() } } }
    @Published var fadeSalida = 0.0 { didSet { if fadeSalida != oldValue { cambio() } } }
    /// Nombre sin extensión que tendrá el archivo al guardar; empieza siendo el actual.
    @Published var nombre = "" { didSet { if nombre != oldValue { aviso = nil; guardado = nil; error = nil } } }
    let cabezal = Cabezal()

    static let minimo = 0.05 // segundos que debe durar el tramo como mínimo
    private var frecuenciaArchivo = 48_000.0
    private(set) var cuadros: Int64 = 0
    private var carga = Cancelador()
    private var exportacion: Cancelador?
    private var temporal: URL?
    private var reproductor: Reproductor?
    private var toque = 0
    private var reloj: Timer?

    var edicion: Edicion {
        func c(_ s: Double) -> Int64 { min(cuadros, max(0, Int64((s * frecuenciaArchivo).rounded()))) }
        // El extremo final se toma exacto para no perder el último cuadro al redondear.
        return Edicion(inicio: c(inicio), fin: fin >= duracion ? cuadros : c(fin), entrada: c(fadeEntrada), salida: c(fadeSalida))
    }
    var audioCambiado: Bool {
        let e = edicion
        return url != nil && (e.cuadros < cuadros || e.entrada > 0 || e.salida > 0)
    }
    private var nombreActual: String { url?.deletingPathExtension().lastPathComponent ?? "" }
    var nombreCambiado: Bool { url != nil && nombre != nombreActual }
    var hayCambios: Bool { audioCambiado || nombreCambiado }

    /// Deja el nombre escrito en uno que se pueda usar; vacío vuelve al actual.
    func revisarNombre() {
        guard let url, nombre != nombreActual else { return }
        var n = nombreValido(nombre)
        let ext = "." + url.pathExtension.lowercased()
        if n.lowercased().hasSuffix(ext) { n = nombreValido(String(n.dropLast(ext.count))) }
        let final = n.isEmpty ? nombreActual : n
        if nombre != final { nombre = final }
    }
    var ocupado: Bool { progreso != nil }

    // MARK: Abrir

    func elegir() -> Bool {
        let p = NSOpenPanel()
        p.allowedContentTypes = Formato.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
        p.directoryURL = url?.deletingLastPathComponent() ?? URL(fileURLWithPath: Modelo.shared.carpeta)
        p.prompt = "Editar"
        guard p.runModal() == .OK, let u = p.url else { return false }
        abrir(u)
        return true
    }

    func abrir(_ u: URL, aviso textoAviso: String? = nil) {
        guard !ocupado else { return }
        pausar()
        carga.cancelar()
        url = nil; nombre = ""; picos = []; cargando = false; guardado = nil; aviso = nil; error = nil
        if Modelo.shared.estaGrabando(u) {
            error = "Ese archivo se está grabando. Detén la grabación para editarlo."
            return
        }
        do {
            let f = try AVAudioFile(forReading: u)
            guard f.length > 0 else { throw ErrorGrabador("El archivo no tiene audio.") }
            _ = try ajustesIguales(a: f)
            cuadros = f.length
            frecuenciaArchivo = f.processingFormat.sampleRate
            comprimido = f.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC
        } catch let e as ErrorGrabador { error = e.errorDescription; return } catch {
            self.error = "No se pudo abrir \(u.lastPathComponent). Puede estar dañado o incompleto."
            return
        }
        url = u
        nombre = nombreActual
        duracion = Double(cuadros) / frecuenciaArchivo
        inicio = 0; fin = duracion; fadeEntrada = 0; fadeSalida = 0
        cabezal.segundo = 0
        aviso = textoAviso // al final: cambiar los fades borra el aviso
        cargando = true
        let c = Cancelador()
        carga = c
        Task.detached(priority: .userInitiated) {
            let r = try? calcularPicos(u, n: 4000, cancelador: c) { parcial in
                Task { @MainActor in if !c.cancelado, Editor.shared.cargando { Editor.shared.picos = parcial } }
            }
            await MainActor.run {
                guard !c.cancelado else { return }
                Editor.shared.cargando = false
                if let r { Editor.shared.picos = r }
            }
        }
    }

    // MARK: Recorte

    private func cambio() { pausar(); aviso = nil; guardado = nil }

    func moverInicio(_ s: Double) {
        cambio()
        inicio = max(0, min(s, fin - Self.minimo))
        cabezal.segundo = max(cabezal.segundo, inicio)
    }
    func moverFin(_ s: Double) {
        cambio()
        fin = min(duracion, max(s, inicio + Self.minimo))
        cabezal.segundo = min(cabezal.segundo, fin)
    }
    func moverCabezal(_ s: Double) { pausar(); cabezal.segundo = max(0, min(duracion, s)) }
    func restablecer() { cambio(); nombre = nombreActual; inicio = 0; fin = duracion; fadeEntrada = 0; fadeSalida = 0; cabezal.segundo = 0 }

    // MARK: Vista previa

    func alternar() { sonando ? pausar() : reproducir() }

    private func reproducir() {
        guard let url, !ocupado else { return }
        let e = edicion
        var desde = Int64(cabezal.segundo * frecuenciaArchivo)
        if desde < e.inicio || desde >= e.fin - 1 { desde = e.inicio }
        toque += 1
        let este = toque
        do {
            reproductor = try Reproductor(url: url, edicion: e, desde: desde) {
                Task { @MainActor in Editor.shared.terminoDeSonar(este) }
            }
        } catch { self.error = "No se pudo reproducir: \(error.localizedDescription)"; return }
        sonando = true
        let t = Timer(timeInterval: 1 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { Editor.shared.seguir() }
        }
        RunLoop.main.add(t, forMode: .common)
        reloj = t
    }

    private func seguir() {
        if let reproductor { cabezal.segundo = Double(reproductor.cuadro) / frecuenciaArchivo }
    }

    private func terminoDeSonar(_ este: Int) {
        guard este == toque, sonando else { return }
        pausar()
        if cabezal.segundo >= fin - 0.1 { cabezal.segundo = inicio }
    }

    func pausar() {
        guard sonando else { return }
        seguir()
        reloj?.invalidate()
        reproductor?.detener()
        reproductor = nil
        sonando = false
    }

    // MARK: Guardar

    func guardar(reemplazando: Bool) {
        revisarNombre()
        guard let url, !ocupado, hayCambios else { return }
        pausar()
        error = nil; aviso = nil; guardado = nil
        let carpeta = url.deletingLastPathComponent(), ext = url.pathExtension
        guard !nombreCambiado || nombre.utf8.count <= 220 else { error = "El nombre es demasiado largo. Usa uno más corto."; return }
        // El nombre con el que queda el archivo si se reemplaza el original.
        let destino = nombreCambiado ? carpeta.appendingPathComponent("\(nombre).\(ext)") : url
        if reemplazando, nombreCambiado, existeOtro(destino, distintoDe: url) {
            error = "Ya existe otro archivo llamado \(destino.lastPathComponent). Elige otro nombre."
            return
        }
        if reemplazando, !audioCambiado { // solo cambia el nombre: el audio no se toca
            do {
                try FileManager.default.moveItem(at: url, to: destino)
                Modelo.shared.actualizarUltimo(de: url, a: destino, segundos: duracion)
                abrir(destino, aviso: "Ahora se llama \(destino.lastPathComponent)")
                guardado = destino
            } catch { self.error = "No se pudo cambiar el nombre: \(error.localizedDescription)" }
            return
        }
        // Se escribe aparte y se mueve al final: un fallo nunca deja un archivo a medias con el nombre bueno.
        let tmp = carpeta.appendingPathComponent(".grabador-\(UUID().uuidString).\(ext)")
        let e = edicion, c = Cancelador(), soloCopia = !audioCambiado
        exportacion = c
        temporal = tmp
        progreso = 0
        Task.detached(priority: .userInitiated) {
            var fallo: Error?
            var ultimo = Date.distantPast
            do {
                if soloCopia { // sin cambios en el audio, la copia es exacta
                    try FileManager.default.copyItem(at: url, to: tmp)
                    if c.cancelado { throw CancellationError() }
                } else { try exportar(url, a: tmp, edicion: e, cancelador: c) { p in
                    guard Date().timeIntervalSince(ultimo) > 0.1 else { return }
                    ultimo = Date()
                    Task { @MainActor in if Editor.shared.ocupado, !c.cancelado { Editor.shared.progreso = p } }
                } }
            } catch { fallo = error }
            let f = fallo
            await MainActor.run { Editor.shared.terminar(url, tmp, reemplazando ? destino : nil, f) }
        }
    }

    /// En un disco que no distingue mayúsculas, «Voz» y «voz» son el mismo archivo y sí se puede renombrar.
    private func existeOtro(_ u: URL, distintoDe original: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: u.path) else { return false }
        func id(_ x: URL) -> NSObjectProtocol? {
            (try? URL(fileURLWithPath: x.path).resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        }
        guard let a = id(u), let b = id(original) else { return true }
        return !a.isEqual(b)
    }

    /// `reemplazo` es la ubicación final si se reemplaza el original; nil crea un archivo nuevo.
    private func terminar(_ original: URL, _ tmp: URL, _ reemplazo: URL?, _ fallo: Error?) {
        progreso = nil; exportacion = nil; temporal = nil
        do {
            if let fallo { throw fallo }
            if let reemplazo {
                try reemplazar(original, con: tmp, como: reemplazo)
                Modelo.shared.actualizarUltimo(de: original, a: reemplazo, segundos: Double(edicion.cuadros) / frecuenciaArchivo)
                abrir(reemplazo, aviso: "Reemplazado. El original está en la Papelera.")
                guardado = reemplazo
            } else {
                let destino = urlLibre(carpeta: original.deletingLastPathComponent(),
                                       nombre: nombreCambiado ? nombre : nombreActual + " (editado)",
                                       ext: original.pathExtension)
                try FileManager.default.moveItem(at: tmp, to: destino)
                // Con nombre propio se pasa a la copia; si no, sigue el original para sacar más recortes.
                if nombreCambiado { abrir(destino) }
                guardado = destino
                aviso = "Guardado como \(destino.lastPathComponent)"
            }
        } catch is CancellationError {
            aviso = "Guardado cancelado. No se cambió nada."
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            self.error = "No se pudo guardar: \(error.localizedDescription)"
        }
    }

    func cancelarGuardado() { exportacion?.cancelar() }

    func cerrarAntesDeSalir() {
        pausar()
        exportacion?.cancelar()
        if let temporal { try? FileManager.default.removeItem(at: temporal) }
    }
}

// MARK: - Vistas

struct Onda: View {
    @ObservedObject var ed: Editor
    @ObservedObject var cabezal: Cabezal
    private enum Agarre { case inicio, fin, cabezal }
    @State private var agarre: Agarre?

    var body: some View {
        GeometryReader { g in
            let ancho = g.size.width
            let x = { (s: Double) in ed.duracion > 0 ? ancho * s / ed.duracion : 0 }
            ZStack(alignment: .topLeading) {
                OndaDePolvo(picos: ed.picos, edicion: ed.edicion, cuadros: ed.cuadros, animada: ed.sonando)
                marcador(x: x(ed.inicio), alto: g.size.height)
                marcador(x: x(ed.fin), alto: g.size.height)
                Rectangle().fill(.red).frame(width: 1.5, height: g.size.height).offset(x: x(cabezal.segundo) - 0.75)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard ed.duracion > 0, !ed.ocupado else { return }
                    if agarre == nil {
                        let di = abs(v.startLocation.x - x(ed.inicio)), df = abs(v.startLocation.x - x(ed.fin))
                        agarre = min(di, df) > 10 ? .cabezal : di < df ? .inicio : .fin
                    }
                    let s = max(0, min(1, v.location.x / ancho)) * ed.duracion
                    switch agarre! {
                    case .inicio: ed.moverInicio(s)
                    case .fin: ed.moverFin(s)
                    case .cabezal: ed.moverCabezal(s)
                    }
                }
                .onEnded { _ in agarre = nil })
        }
        .frame(height: 140)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .tarjetaDeCristal()
        .accessibilityLabel("Forma de onda")
    }

    private func marcador(x: Double, alto: Double) -> some View {
        Rectangle().fill(Color.accentColor).frame(width: 2, height: alto)
            .overlay(alignment: .top) { Capsule().fill(Color.accentColor).frame(width: 10, height: 18) }
            .frame(width: 10).offset(x: x - 5)
    }
}

struct CampoTiempo: View {
    let titulo: String
    let valor: Double
    let fijar: (Double) -> Void
    @State private var texto = ""
    @FocusState private var enfocado: Bool

    var body: some View {
        TextField(titulo, text: $texto)
            .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit()
            .multilineTextAlignment(.trailing).frame(width: 104)
            .focused($enfocado)
            .onAppear { texto = escribirTiempo(valor) }
            .onChange(of: valor) { texto = escribirTiempo(valor) }
            .onSubmit(confirmar)
            .onChange(of: enfocado) { if !enfocado { confirmar() } }
    }

    private func confirmar() {
        if texto != escribirTiempo(valor), let s = leerTiempo(texto) { fijar(s) }
        texto = escribirTiempo(valor)
    }
}

struct Posicion: View {
    @ObservedObject var cabezal: Cabezal
    var body: some View { Text(escribirTiempo(cabezal.segundo)).font(.posicion).fixedSize() }
}

struct VentanaEditor: View {
    @ObservedObject var ed = Editor.shared
    @State private var preguntar = false
    @State private var renombrando = false
    @FocusState private var nombreEnfocado: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if ed.url == nil {
                        Text("Ninguna grabación abierta").font(.titulo).accessibilityAddTraits(.isHeader)
                    } else { titulo.disabled(ed.ocupado) }
                    if ed.url != nil {
                        Text("Dura \(escribirTiempo(ed.duracion)) · quedará en \(escribirTiempo(ed.fin - ed.inicio))")
                            .font(.body).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer()
                if ed.cargando { ProgressView().controlSize(.small) }
                Button("Abrir…") { _ = ed.elegir() }.botonDeCristal().controlSize(.large).disabled(ed.ocupado)
            }
            if ed.url != nil {
                Onda(ed: ed, cabezal: ed.cabezal)
                controles.disabled(ed.ocupado)
                if ed.comprimido {
                    Text("M4A se vuelve a comprimir al guardar, con una pérdida de calidad pequeña.")
                        .font(.detalle).foregroundStyle(.secondary)
                }
            }
            if let e = ed.error {
                MensajeDeError(texto: e)
            }
            if ed.url != nil { Divider(); pie.controlSize(.large) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 20)
        .frame(minWidth: 660, idealWidth: 720, maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .ventanaDeCristal()
        .onAppear { Presencia.abrir("editor") }
        .onDisappear { renombrando = false; ed.pausar(); Presencia.cerrar("editor") }
        .onChange(of: ed.url) { renombrando = false }
        .confirmationDialog(ed.audioCambiado ? "¿Reemplazar el original o crear una copia?" : "¿Renombrar el original o crear una copia?",
                            isPresented: $preguntar) {
            Button("Crear copia nueva") { ed.guardar(reemplazando: false) }.keyboardShortcut(.defaultAction)
            Button(ed.audioCambiado ? "Reemplazar original" : "Renombrar original") { ed.guardar(reemplazando: true) }
            Button("Cancelar", role: .cancel) {}
        } message: { Text(explicacion) }
    }

    private var ext: String { ed.url.map { "." + $0.pathExtension } ?? "" }

    private var explicacion: String {
        let actual = ed.url?.lastPathComponent ?? "", nuevo = ed.nombre + ext
        return switch (ed.audioCambiado, ed.nombreCambiado) {
        case (true, true): "La versión editada se llamará «\(nuevo)». Si reemplazas, «\(actual)» irá a la Papelera."
        case (true, false): "Si reemplazas, la versión editada ocupará el lugar de «\(actual)» y el original irá a la Papelera."
        default: "«\(actual)» pasará a llamarse «\(nuevo)», o quedará igual junto a una copia con ese nombre."
        }
    }

    private func guardar() {
        ed.revisarNombre()
        renombrando = false
        if ed.hayCambios { preguntar = true }
    }

    @ViewBuilder private var titulo: some View {
        if renombrando {
            HStack(spacing: 2) {
                TextField("Nombre del archivo", text: $ed.nombre)
                    .textFieldStyle(.plain).focused($nombreEnfocado)
                    .onSubmit(guardar)
                    .onExitCommand { ed.nombre = ""; ed.revisarNombre(); renombrando = false }
                Text(ext).foregroundStyle(.secondary)
            }
            .font(.titulo)
            .padding(.horizontal, 8)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.leading, -8)
            .onAppear { nombreEnfocado = true }
            .onChange(of: nombreEnfocado) { if !nombreEnfocado { ed.revisarNombre(); renombrando = false } }
        } else {
            Button { renombrando = true } label: {
                HStack(spacing: 8) {
                    Text(ed.nombre + ext).font(.titulo).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "pencil").font(.seccion).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cambiar el nombre de \(ed.nombre + ext)")
            .accessibilityLabel("\(ed.nombre + ext), cambiar nombre")
        }
    }

    private var controles: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { ed.alternar() } label: {
                    Label(ed.sonando ? "Pausar" : "Escuchar", systemImage: ed.sonando ? "pause.fill" : "play.fill").font(.destacado).frame(width: 90)
                }
                .botonDeCristal().controlSize(.large)
                .keyboardShortcut(renombrando ? nil : KeyboardShortcut(.space, modifiers: [])) // al escribir, espacio es espacio
                Posicion(cabezal: ed.cabezal)
                Spacer()
                Button("Empezar aquí") { ed.moverInicio(ed.cabezal.segundo) }.help("Recorta todo lo anterior a la línea roja")
                Button("Terminar aquí") { ed.moverFin(ed.cabezal.segundo) }.help("Recorta todo lo posterior a la línea roja")
                Button("Restablecer") { ed.restablecer() }.disabled(!ed.hayCambios)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Inicio").font(.destacado)
                    CampoTiempo(titulo: "Inicio", valor: ed.inicio) { ed.moverInicio($0) }
                    Text("Fade in").font(.destacado).padding(.leading, 12)
                    fade("Fade in", $ed.fadeEntrada)
                }
                GridRow {
                    Text("Fin").font(.destacado)
                    CampoTiempo(titulo: "Fin", valor: ed.fin) { ed.moverFin($0) }
                    Text("Fade out").font(.destacado).padding(.leading, 12)
                    fade("Fade out", $ed.fadeSalida)
                }
            }
        }
    }

    private func fade(_ titulo: String, _ v: Binding<Double>) -> some View {
        let seguro = Binding(get: { v.wrappedValue }, set: { v.wrappedValue = max(0, min($0, 3600)) })
        return HStack {
            Slider(value: Binding(get: { min(15, v.wrappedValue) }, set: { v.wrappedValue = ($0 * 10).rounded() / 10 }), in: 0...15)
                .accessibilityLabel(titulo)
            TextField(titulo, value: seguro, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 52)
            Text("s")
        }
    }

    @ViewBuilder private var pie: some View {
        if let p = ed.progreso {
            HStack {
                ProgressView(value: p) { Text("Guardando…") }
                Button("Cancelar") { ed.cancelarGuardado() }
            }
        } else {
            HStack {
                if let a = ed.aviso { Text(a).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if let g = ed.guardado {
                    Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([g]) }
                }
                Spacer()
                Button("Guardar…") { guardar() }
                    .botonPrincipal().keyboardShortcut("s").disabled(!ed.hayCambios)
            }
        }
    }
}

/// La app aparece en el Dock solo mientras tenga alguna ventana abierta.
@MainActor enum Presencia {
    private static var abiertas = Set<String>()
    static func abrir(_ v: String) {
        abiertas.insert(v)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    static func cerrar(_ v: String) {
        abiertas.remove(v)
        if abiertas.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}
