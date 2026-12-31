import Accelerate
import AVFoundation

/// Señal de cancelación compartida entre hilos.
final class Cancelador: @unchecked Sendable {
    private let candado = NSLock()
    private var valor = false
    var cancelado: Bool { candado.withLock { valor } }
    func cancelar() { candado.withLock { valor = true } }
}

/// Recorte y fades, en cuadros del archivo original. `fin` no se incluye.
struct Edicion: Equatable, Sendable {
    let inicio, fin, entrada, salida: Int64

    /// Si los dos fades no caben en el tramo, se acortan en proporción.
    init(inicio: Int64, fin: Int64, entrada: Int64, salida: Int64) {
        self.inicio = inicio
        self.fin = max(inicio, fin)
        let largo = self.fin - inicio
        let e = max(0, entrada), s = max(0, salida)
        if e + s > largo {
            let k = Double(largo) / Double(e + s)
            self.entrada = Int64(Double(e) * k)
            self.salida = Int64(Double(s) * k)
        } else {
            self.entrada = e
            self.salida = s
        }
    }

    var cuadros: Int64 { fin - inicio }

    func ganancia(_ cuadro: Int64) -> Float {
        guard cuadro >= inicio, cuadro < fin else { return 0 }
        var g = 1.0
        let d = cuadro - inicio, r = fin - 1 - cuadro
        if d < entrada { g *= Self.curva(Double(d) / Double(entrada)) }
        if r < salida { g *= Self.curva(Double(r) / Double(salida)) }
        return Float(g)
    }

    /// Curva en S: arranca y termina sin cambios bruscos de volumen.
    private static func curva(_ x: Double) -> Double { 0.5 - 0.5 * cos(.pi * x) }

    /// Aplica los fades a un bloque que empieza en `cuadro`. Fuera de ellos no toca ninguna muestra.
    func aplicar(a b: AVAudioPCMBuffer, desde cuadro: Int64) {
        let n = Int64(b.frameLength)
        guard cuadro < inicio + entrada || cuadro + n > fin - salida else { return }
        for i in 0..<Int(n) {
            let g = ganancia(cuadro + Int64(i))
            if g != 1 { for c in 0..<Int(b.format.channelCount) { b.floatChannelData![c][i] *= g } }
        }
    }
}

/// Ajustes para escribir con el mismo formato y resolución que el archivo de origen.
func ajustesIguales(a f: AVAudioFile) throws -> [String: Any] {
    let d = f.fileFormat.streamDescription.pointee
    var a: [String: Any] = [AVFormatIDKey: d.mFormatID, AVSampleRateKey: d.mSampleRate,
                            AVNumberOfChannelsKey: Int(d.mChannelsPerFrame)]
    switch d.mFormatID {
    case kAudioFormatLinearPCM:
        a[AVLinearPCMBitDepthKey] = Int(d.mBitsPerChannel)
        a[AVLinearPCMIsFloatKey] = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        a[AVLinearPCMIsBigEndianKey] = d.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
    case kAudioFormatFLAC, kAudioFormatAppleLossless:
        a[AVEncoderBitDepthHintKey] = [1: 16, 2: 20, 3: 24, 4: 32][d.mFormatFlags] ?? 24
    case kAudioFormatMPEG4AAC:
        a[AVEncoderBitRateKey] = 128_000 * Int(min(2, d.mChannelsPerFrame))
    default:
        throw ErrorGrabador("Este tipo de audio no se puede editar.")
    }
    return a
}

/// Escribe el tramo editado en `destino`. Si falla o se cancela, no deja nada en disco.
func exportar(_ origen: URL, a destino: URL, edicion e: Edicion, cancelador: Cancelador,
              progreso: (Double) -> Void = { _ in }) throws {
    let entrada = try AVAudioFile(forReading: origen)
    guard e.inicio >= 0, e.cuadros > 0, e.fin <= entrada.length else { throw ErrorGrabador("El tramo elegido no es válido.") }
    let ajustes = try ajustesIguales(a: entrada)
    do {
        let salida = try AVAudioFile(forWriting: destino, settings: ajustes,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { salida.close() }
        let b = AVAudioPCMBuffer(pcmFormat: entrada.processingFormat, frameCapacity: 65_536)!
        entrada.framePosition = e.inicio
        var pos = e.inicio
        while pos < e.fin {
            if cancelador.cancelado { throw CancellationError() }
            try entrada.read(into: b, frameCount: AVAudioFrameCount(min(65_536, e.fin - pos)))
            guard b.frameLength > 0 else { throw ErrorGrabador("El archivo terminó antes de lo esperado.") }
            e.aplicar(a: b, desde: pos)
            try salida.write(from: b)
            pos += Int64(b.frameLength)
            progreso(Double(pos - e.inicio) / Double(e.cuadros))
        }
    } catch {
        try? FileManager.default.removeItem(at: destino)
        throw error
    }
}

/// Pone `nuevo` en el lugar de `original`, que se va a la Papelera. Devuelve dónde quedó.
@discardableResult
func reemplazar(_ original: URL, con nuevo: URL, como destino: URL) throws -> URL? {
    let fm = FileManager.default
    var papelera: NSURL?
    do { try fm.trashItem(at: original, resultingItemURL: &papelera) } catch {
        throw ErrorGrabador("No se pudo enviar el original a la Papelera, así que no se reemplazó. Guárdalo como nuevo.")
    }
    do { try fm.moveItem(at: nuevo, to: destino) } catch {
        if let p = papelera as URL? { try? fm.moveItem(at: p, to: original) }
        throw error
    }
    return papelera as URL?
}

/// Pico (0...1) de cada uno de los `n` tramos del archivo.
func calcularPicos(_ url: URL, n: Int, cancelador: Cancelador, avance: ([Float]) -> Void) throws -> [Float] {
    let f = try AVAudioFile(forReading: url)
    var picos = [Float](repeating: 0, count: n)
    guard f.length > 0 else { return picos }
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 262_144)!
    var pos: Int64 = 0
    var ultimo = Date()
    while pos < f.length {
        if cancelador.cancelado { throw CancellationError() }
        try f.read(into: b)
        let leidos = Int64(b.frameLength)
        if leidos == 0 { break }
        var i: Int64 = 0
        while i < leidos {
            let k = min(n - 1, Int((pos + i) * Int64(n) / f.length))
            // Primer cuadro del tramo siguiente.
            let sig = (Int64(k + 1) * f.length + Int64(n) - 1) / Int64(n)
            let m = max(1, min(leidos - i, sig - pos - i))
            for c in 0..<Int(b.format.channelCount) {
                var p: Float = 0
                vDSP_maxmgv(b.floatChannelData![c] + Int(i), 1, &p, vDSP_Length(m))
                picos[k] = max(picos[k], p)
            }
            i += m
        }
        pos += leidos
        if Date().timeIntervalSince(ultimo) > 0.2 { avance(picos); ultimo = Date() }
    }
    return picos
}

/// Reproduce el tramo con el mismo proceso que usa `exportar`, para que suene igual que el resultado.
final class Reproductor: @unchecked Sendable {
    private let motor = AVAudioEngine()
    private let nodo = AVAudioPlayerNode()
    private let cola = DispatchQueue(label: "grabador.vista-previa")
    private let archivo: AVAudioFile
    private let edicion: Edicion
    private let desde: Int64
    private var pos: Int64
    private var pendientes = 0
    private var activo = true
    private let alTerminar: @Sendable () -> Void
    private var observador: NSObjectProtocol?

    init(url: URL, edicion: Edicion, desde: Int64, alTerminar: @escaping @Sendable () -> Void) throws {
        archivo = try AVAudioFile(forReading: url)
        self.edicion = edicion
        self.desde = desde
        self.alTerminar = alTerminar
        pos = desde
        archivo.framePosition = desde
        motor.attach(nodo)
        motor.connect(nodo, to: motor.mainMixerNode, format: archivo.processingFormat)
        cola.sync { for _ in 0..<3 { encolar() } }
        try motor.start()
        nodo.play()
        // Al cambiar de audífonos o bocinas, el motor se detiene solo.
        observador = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: motor, queue: nil) { _ in
            alTerminar()
        }
    }

    private func encolar() {
        guard activo, pos < edicion.fin,
              let b = AVAudioPCMBuffer(pcmFormat: archivo.processingFormat, frameCapacity: 24_000),
              (try? archivo.read(into: b, frameCount: AVAudioFrameCount(min(24_000, edicion.fin - pos)))) != nil,
              b.frameLength > 0 else { return }
        edicion.aplicar(a: b, desde: pos)
        pos += Int64(b.frameLength)
        pendientes += 1
        nodo.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.cola.async {
                guard self.activo else { return }
                self.pendientes -= 1
                self.encolar()
                if self.pendientes == 0 { self.alTerminar() }
            }
        }
    }

    /// Cuadro del archivo que está sonando.
    var cuadro: Int64 {
        guard let t = nodo.lastRenderTime, t.isSampleTimeValid, let p = nodo.playerTime(forNodeTime: t) else { return desde }
        return min(edicion.fin, desde + max(0, p.sampleTime))
    }

    func detener() {
        cola.sync { activo = false }
        if let observador { NotificationCenter.default.removeObserver(observador) }
        observador = nil
        nodo.stop()
        motor.stop()
    }
}

/// "1:02:03.456", "02:03.4" o "3,5" en segundos.
func leerTiempo(_ s: String) -> Double? {
    let partes = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        .split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(partes.count) else { return nil }
    var total = 0.0
    for p in partes {
        guard let v = Double(p), v.isFinite, v >= 0 else { return nil }
        total = total * 60 + v
    }
    return total
}

func escribirTiempo(_ s: Double) -> String {
    let ms = Int((max(0, s) * 1000).rounded())
    let h = ms / 3_600_000, m = ms / 60_000 % 60, r = ms % 60_000
    let fin = String(format: "%02d:%02d.%03d", m, r / 1000, r % 1000)
    return h > 0 ? "\(h):\(fin)" : fin
}
