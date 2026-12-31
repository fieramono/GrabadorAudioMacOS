import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor final class Nivel: ObservableObject {
    @Published var valor = 0.0
    @Published var saturado = false
}

@MainActor final class Modelo: ObservableObject {
    static let shared = Modelo()
    enum Estado { case inactivo, iniciando, grabando, terminando }

    @Published private(set) var estado = Estado.inactivo
    @Published private(set) var segundos = 0
    @Published var error: String?
    @Published var faltaPermiso = false
    @Published private(set) var ultimo: URL?
    @Published private(set) var resumen: String?
    let nivel = Nivel()

    @AppStorage("formato") var formato = Formato.wav
    @AppStorage("duracion") var duracion = 0          // segundos; 0 = sin límite, -1 = personalizada
    @AppStorage("minutos") var minutos = 10
    @AppStorage("segundosExtra") var segundosExtra = 0
    @AppStorage("carpeta") var carpeta = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music").path
    @Published var nombre = ""
    @Published var fuente = ""                        // bundle id; vacío = todo el sistema

    private var grabador: Grabador?
    private var stream: SCStream?
    private var reloj: Timer?
    private var comienzo = Date()
    private var limite: Double?
    private var intento = 0
    private var ultimaSaturacion = Date.distantPast
    private var actividad: NSObjectProtocol?

    var limiteElegido: Double? {
        switch duracion {
        case 0: nil
        case -1: Double(max(0, minutos) * 60 + max(0, segundosExtra))
        default: Double(duracion)
        }
    }
    var activo: Bool { estado != .inactivo }
    var tiempo: String { Self.reloj(segundos) }
    var restante: String? { limite.map { "Quedan " + Self.reloj(max(0, Int($0) - segundos)) } }
    static func reloj(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                  : String(format: "%02d:%02d", s / 60, s % 60)
    }

    func iniciar() {
        guard estado == .inactivo else { return }
        error = nil
        if let l = limiteElegido, l < 1 { error = "La duración debe ser de al menos 1 segundo."; return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            faltaPermiso = true
            return
        }
        faltaPermiso = false
        estado = .iniciando
        segundos = 0
        intento += 1
        let este = intento
        Task { await arrancar(este) }
        // macOS a veces no responde al iniciar la captura: no quedarse esperando para siempre.
        Task {
            try? await Task.sleep(for: .seconds(20))
            if intento == este, estado == .iniciando {
                cancelar()
                error = "macOS no respondió al iniciar la captura. Inténtalo de nuevo."
            }
        }
    }

    func cancelar() {
        guard estado == .iniciando else { return }
        intento += 1
        estado = .inactivo
    }

    private func arrancar(_ este: Int) async {
        var nuevo: Grabador?
        do {
            let contenido = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard este == intento else { return }
            guard let pantalla = contenido.displays.first else { throw ErrorGrabador("No hay ninguna pantalla activa.") }
            let filtro: SCContentFilter
            if fuente.isEmpty {
                filtro = SCContentFilter(display: pantalla, excludingApplications: [], exceptingWindows: [])
            } else {
                let apps = contenido.applications.filter { $0.bundleIdentifier == fuente }
                guard !apps.isEmpty else { throw ErrorGrabador("La app elegida ya no está abierta. Elige otra fuente.") }
                filtro = SCContentFilter(display: pantalla, including: apps, exceptingWindows: [])
            }
            let conf = SCStreamConfiguration()
            conf.capturesAudio = true
            conf.sampleRate = Int(frecuencia)
            conf.channelCount = 2
            conf.excludesCurrentProcessAudio = true
            // ScreenCaptureKit exige video: se pide el mínimo y se descarta.
            conf.width = 2
            conf.height = 2
            conf.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let dir = URL(fileURLWithPath: carpeta, isDirectory: true)
            var esDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &esDir), esDir.boolValue
            else { throw ErrorGrabador("La carpeta de destino no existe. Elige otra.") }
            let limiteActual = limiteElegido
            let g = try Grabador(url: urlLibre(carpeta: dir, nombre: nombreArchivo(), ext: formato.rawValue),
                                 formato: formato, segundos: limiteActual) { fallo in
                Task { @MainActor in Modelo.shared.finDelMotor(este, fallo) }
            }
            nuevo = g
            let s = SCStream(filter: filtro, configuration: conf, delegate: g)
            try s.addStreamOutput(g, type: .audio, sampleHandlerQueue: g.cola)
            try await s.startCapture()
            guard este == intento else {
                try? await s.stopCapture()
                g.descartar()
                return
            }
            g.comenzar()
            grabador = g
            stream = s
            limite = limiteActual
            comienzo = Date()
            estado = .grabando
            actividad = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Grabando audio")
            let t = Timer(timeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated { Modelo.shared.pulso() }
            }
            RunLoop.main.add(t, forMode: .common)
            reloj = t
        } catch {
            nuevo?.descartar()
            guard este == intento else { return }
            estado = .inactivo
            self.error = error.localizedDescription
        }
    }

    private func nombreArchivo() -> String {
        let n = nombreValido(nombre)
        if !n.isEmpty { return n }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Grabación \(f.string(from: Date()))"
    }

    private func pulso() {
        guard estado == .grabando, let grabador else { return }
        let p = Double(grabador.leerPico())
        let db = p > 0 ? 20 * log10(p) : -60
        nivel.valor = max(max(0, min(1, (db + 60) / 60)), nivel.valor - 0.03)
        // Menos de 0.1 dB por debajo del máximo digital.
        if p >= 0.99 { ultimaSaturacion = Date() }
        let saturado = Date().timeIntervalSince(ultimaSaturacion) < 0.4
        if nivel.saturado != saturado { nivel.saturado = saturado }
        let t = Date().timeIntervalSince(comienzo)
        if Int(t) != segundos { segundos = Int(t) }
        // Respaldo por si la fuente no envía audio y el motor no llega al límite.
        if let limite, t > limite + 0.6 { Task { await detener() } }
    }

    private func finDelMotor(_ este: Int, _ fallo: String?) {
        guard este == intento else { return }
        Task {
            await detener()
            if let fallo { error = fallo }
        }
    }

    func detener() async {
        guard estado == .grabando, let grabador, let stream else { return }
        estado = .terminando
        reloj?.invalidate()
        let fin = CMClockGetTime(CMClockGetHostTimeClock())
        try? await stream.stopCapture()
        let r = grabador.cerrar(fin: fin)
        self.grabador = nil
        self.stream = nil
        if let actividad { ProcessInfo.processInfo.endActivity(actividad) }
        actividad = nil
        nivel.valor = 0
        nivel.saturado = false
        ultimo = r.urls.first
        resumen = "\(Self.reloj(Int(r.segundos.rounded())))"
            + (r.urls.count > 1 ? " en \(r.urls.count) archivos" : "")
            + (r.pico == 0 ? " · solo silencio" : "")
        estado = .inactivo
    }

    /// Síncrono a propósito: esperar tareas mientras la app termina puede bloquearla.
    func cerrarAntesDeSalir() {
        cancelar()
        _ = grabador?.cerrar(fin: CMClockGetTime(CMClockGetHostTimeClock()))
    }

    func estaGrabando(_ u: URL) -> Bool { grabador?.usa(u) ?? false }

    /// El editor cambió el archivo: la ventana principal debe seguir mostrándolo.
    func actualizarUltimo(de u: URL, a nuevo: URL, segundos: Double) {
        guard u == ultimo else { return }
        ultimo = nuevo
        resumen = Self.reloj(Int(segundos.rounded()))
    }

    func elegirCarpeta() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Elegir"
        p.directoryURL = URL(fileURLWithPath: carpeta)
        if p.runModal() == .OK, let u = p.url { carpeta = u.path }
    }

    func mostrarUltimo() {
        if let ultimo { NSWorkspace.shared.activateFileViewerSelecting([ultimo]) }
    }

    func reabrir() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

struct AppAbierta: Identifiable, Hashable { let id: String; let nombre: String }

func appsAbiertas() -> [AppAbierta] {
    var vistas = Set<String>()
    return NSWorkspace.shared.runningApplications.compactMap { a in
        guard a.activationPolicy == .regular, let id = a.bundleIdentifier,
              id != Bundle.main.bundleIdentifier, vistas.insert(id).inserted else { return nil }
        return AppAbierta(id: id, nombre: a.localizedName ?? id)
    }.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
}

struct Ventana: View {
    @ObservedObject var m = Modelo.shared
    @State private var apps = appsAbiertas()
    @State private var visible = false
    /// En segundo plano el botón de cristal pierde el rojo, y el texto blanco no se vería.
    @Environment(\.appearsActive) private var activa
    @Environment(\.openWindow) private var abrirVentana

    var body: some View {
        VStack(spacing: 0) {
            encabezado
            Form {
                Section {
                    Picker("Fuente", selection: $m.fuente) {
                        Text("Todo el sistema").tag("")
                        Divider()
                        ForEach(apps) { Text($0.nombre).tag($0.id) }
                    }
                    Picker("Formato", selection: $m.formato) {
                        ForEach(Formato.allCases) { Text($0.nombre).tag($0) }
                    }
                    Picker("Duración", selection: $m.duracion) {
                        Text("Hasta que la detenga").tag(0)
                        Divider()
                        ForEach([1, 5, 15, 30, 60, 120], id: \.self) { n in
                            Text(n < 60 ? "\(n) min" : "\(n / 60) h").tag(n * 60)
                        }
                        Divider()
                        Text("Personalizada").tag(-1)
                    }
                    if m.duracion == -1 {
                        LabeledContent("Tiempo") {
                            HStack(spacing: 6) {
                                TextField("Minutos", value: $m.minutos, format: .number.grouping(.never)).frame(width: 56)
                                Text("min")
                                TextField("Segundos", value: $m.segundosExtra, format: .number.grouping(.never)).frame(width: 48)
                                Text("s")
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                        }
                    }
                } header: { Text("Audio").font(.seccion) }
                Section {
                    TextField("Nombre", text: $m.nombre, prompt: Text("Fecha y hora"))
                    LabeledContent("Guardar en") {
                        HStack {
                            Text((m.carpeta as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).help(m.carpeta)
                            Button("Cambiar…") { m.elegirCarpeta() }
                        }
                    }
                } header: { Text("Archivo").font(.seccion) }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(m.activo)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 12) {
                if m.faltaPermiso { permiso }
                if let e = m.error {
                    MensajeDeError(texto: e)
                }
                control
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 440)
        .fixedSize()
        .overlayPreferenceValue(Huecos.self) { huecos in
            GeometryReader { g in
                // Al cerrar la ventana SwiftUI conserva la vista: hay que quitar la animación a mano.
                if visible, let esfera = huecos[.esfera] {
                    PolvoViajero(nivel: m.nivel, esfera: g[esfera], panel: huecos[.ondas].map { g[$0] },
                                 pensando: m.estado == .iniciando)
                }
            }
        }
        .ventanaDeCristal()
        .onAppear { visible = true; Presencia.abrir("principal") }
        .onDisappear { visible = false; Presencia.cerrar("principal") } // queda solo en la barra de menú
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            apps = appsAbiertas()
            if !m.activo, !m.fuente.isEmpty, !apps.contains(where: { $0.id == m.fuente }) { m.fuente = "" }
        }
    }

    private var encabezado: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Grabador").font(.titulo).accessibilityAddTraits(.isHeader)
                Text(situacion).font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            // La esfera sube a la altura de los botones de la ventana, que están al otro lado.
            Color.clear.frame(width: 88, height: 88).hueco(.esfera).padding(.top, -26)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private var situacion: String {
        switch m.estado {
        case .inactivo: "Listo para grabar"
        case .iniciando: "Iniciando…"
        case .grabando: "Grabando " + (apps.first { $0.id == m.fuente }?.nombre ?? "todo el sistema")
        case .terminando: "Guardando…"
        }
    }

    private var permiso: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Falta el permiso de macOS").font(.seccion)
            Text("Activa Grabador en Grabación de pantalla y audio del sistema, y después reabre la app. Solo se guarda audio.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Abrir Ajustes") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
                Button("Reabrir Grabador") { m.reabrir() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .tarjetaDeCristal()
    }

    @ViewBuilder private var control: some View {
        switch m.estado {
        case .inactivo:
            Button { m.iniciar() } label: {
                Label("Grabar", systemImage: "record.circle").font(.seccion).foregroundStyle(activa ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity)
            }
            .botonPrincipal().tint(.red).controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            if let u = m.ultimo, let r = m.resumen {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(u.lastPathComponent).font(.destacado).lineLimit(1).truncationMode(.middle)
                            .help(u.lastPathComponent)
                        Text(r).font(.detalle).foregroundStyle(.secondary).monospacedDigit()
                    }
                    HStack {
                        Button("Editar") { Editor.shared.abrir(u); abrirVentana(id: "editor") }
                        Button("Mostrar en Finder") { m.mostrarUltimo() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .tarjetaDeCristal()
            }
            Button("Editar otra grabación…") { if Editor.shared.elegir() { abrirVentana(id: "editor") } }
                .buttonStyle(.link)
        case .iniciando:
            HStack { ProgressView().controlSize(.small); Text("Iniciando…"); Spacer(); Button("Cancelar") { m.cancelar() } }
        case .grabando, .terminando:
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(m.tiempo).font(.cifra)
                    Spacer()
                    if let r = m.restante { Text(r).font(.body).foregroundStyle(.secondary).monospacedDigit() }
                }
                Color.clear.frame(height: 120).hueco(.ondas)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .tarjetaDeCristal()
            Button { Task { await m.detener() } } label: {
                Label(m.estado == .terminando ? "Guardando…" : "Detener", systemImage: "stop.fill").font(.seccion)
                    .foregroundStyle(m.estado == .terminando ? .secondary : .primary).frame(maxWidth: .infinity)
            }
            .botonDeCristal().controlSize(.extraLarge).keyboardShortcut(.defaultAction).disabled(m.estado == .terminando)
        }
    }
}

struct Menu_: View {
    @ObservedObject var m = Modelo.shared
    @Environment(\.openWindow) private var abrir

    var body: some View {
        switch m.estado {
        case .inactivo:
            Button("Grabar") {
                m.iniciar()
                if m.faltaPermiso || m.error != nil { mostrar() }
            }
        case .iniciando:
            Button("Cancelar inicio") { m.cancelar() }
        case .grabando, .terminando:
            Button("Detener y guardar") { Task { await m.detener() } }.disabled(m.estado == .terminando)
        }
        if let e = m.error { Text(e) }
        Divider()
        Button("Mostrar opciones") { mostrar() }
        Button("Mostrar última grabación") { m.mostrarUltimo() }.disabled(m.ultimo == nil)
        Button("Editar última grabación") {
            if let u = m.ultimo { Editor.shared.abrir(u); mostrarEditor() }
        }.disabled(m.ultimo == nil || m.activo)
        Button("Editar otra grabación…") {
            NSApp.activate()
            if Editor.shared.elegir() { mostrarEditor() }
        }
        Divider()
        Button("Salir de Grabador") { NSApp.terminate(nil) }
    }

    private func mostrarEditor() {
        NSApp.setActivationPolicy(.regular)
        abrir(id: "editor")
        NSApp.activate()
    }

    private func mostrar() {
        NSApp.setActivationPolicy(.regular)
        abrir(id: "principal")
        NSApp.activate()
    }
}

struct Etiqueta: View {
    @ObservedObject var m = Modelo.shared
    var body: some View {
        if m.estado == .grabando {
            Image(systemName: "record.circle.fill")
            Text(m.tiempo).monospacedDigit()
        } else {
            Image(systemName: "waveform").accessibilityLabel("Grabador")
        }
    }
}

final class Delegado: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        Modelo.shared.cerrarAntesDeSalir()
        Editor.shared.cerrarAntesDeSalir()
        return .terminateNow
    }
}

@main struct GrabadorApp: App {
    @NSApplicationDelegateAdaptor(Delegado.self) var delegado
    var body: some Scene {
        Window("Grabador", id: "principal") { Ventana() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.presented)
            .restorationBehavior(.disabled)
        Window("Editor", id: "editor") { VentanaEditor() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
        MenuBarExtra { Menu_() } label: { Etiqueta() }
    }
}
