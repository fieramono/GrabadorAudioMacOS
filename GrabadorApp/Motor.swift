import AVFoundation
import ScreenCaptureKit

enum Formato: String, CaseIterable, Identifiable {
    case wav, flac, caf, m4a
    var id: String { rawValue }
    var nombre: String {
        switch self {
        case .wav: "WAV · 24 bits, sin pérdida"
        case .flac: "FLAC · 24 bits, sin pérdida y más ligero"
        case .caf: "CAF · 32 bits flotante, para editar"
        case .m4a: "M4A · AAC 256 kbps, para compartir"
        }
    }
    var ajustes: [String: Any] {
        var a: [String: Any] = [AVSampleRateKey: frecuencia, AVNumberOfChannelsKey: 2]
        switch self {
        case .wav:
            a[AVFormatIDKey] = kAudioFormatLinearPCM
            a[AVLinearPCMBitDepthKey] = 24
            a[AVLinearPCMIsFloatKey] = false
            a[AVLinearPCMIsBigEndianKey] = false
        case .flac:
            a[AVFormatIDKey] = kAudioFormatFLAC
            a[AVEncoderBitDepthHintKey] = 24
        case .caf:
            a[AVFormatIDKey] = kAudioFormatLinearPCM
            a[AVLinearPCMBitDepthKey] = 32
            a[AVLinearPCMIsFloatKey] = true
        case .m4a:
            a[AVFormatIDKey] = kAudioFormatMPEG4AAC
            a[AVEncoderBitRateKey] = 256_000
        }
        return a
    }
}

let frecuencia = 48_000.0

struct ErrorGrabador: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Escribe el audio del sistema en disco. Todo su estado se toca solo desde `cola`.
final class Grabador: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let cola = DispatchQueue(label: "grabador.audio")
    private let base: URL
    private let formato: Formato
    private let limite: Int64?      // cuadros totales
    private let maxParte: Int64     // cuadros por archivo (un WAV no puede pasar de 4 GB)
    private let alTerminar: @Sendable (String?) -> Void
    private let pcm = AVAudioFormat(standardFormatWithSampleRate: frecuencia, channels: 2)!

    private var archivo: AVAudioFile?
    private var urls: [URL] = []
    private var inicio: CMTime?
    private var cuadros: Int64 = 0
    private var cuadrosParte: Int64 = 0
    private var pico: Float = 0
    private var picoTotal: Float = 0
    private var avisado = false

    init(url: URL, formato: Formato, segundos: Double?, maxParte: Int64? = nil,
         alTerminar: @escaping @Sendable (String?) -> Void) throws {
        base = url
        self.formato = formato
        limite = segundos.map { Int64(($0 * frecuencia).rounded()) }
        self.maxParte = maxParte ?? (formato == .wav ? Int64(4 * 3600 * frecuencia) : .max)
        self.alTerminar = alTerminar
        super.init()
        try abrir(url)
    }

    private func abrir(_ u: URL) throws {
        archivo?.close()
        archivo = try AVAudioFile(forWriting: u, settings: formato.ajustes,
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        urls.append(u)
        cuadrosParte = 0
    }

    /// Fija el instante cero; los huecos se miden contra él.
    func comenzar(en t: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        cola.sync { inicio = t }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of tipo: SCStreamOutputType) {
        guard tipo == .audio, sb.isValid, sb.numSamples > 0 else { return }
        do {
            try sb.withAudioBufferList { lista, _ in
                guard let d = sb.formatDescription?.audioStreamBasicDescription,
                      d.mSampleRate == frecuencia, d.mChannelsPerFrame == 2,
                      let b = AVAudioPCMBuffer(pcmFormat: pcm, bufferListNoCopy: lista.unsafePointer)
                else { throw ErrorGrabador("Formato de audio inesperado.") }
                try recibir(b, pts: sb.presentationTimeStamp)
            }
        } catch { fallar(error) }
    }

    /// Se llama desde `cola`.
    func recibir(_ b: AVAudioPCMBuffer, pts: CMTime) throws {
        guard let inicio, archivo != nil else { return }
        let esperado = Int64(((pts - inicio).seconds * frecuencia).rounded())
        if esperado - cuadros > 480 { try silencio(esperado - cuadros) }
        for c in 0..<2 {
            let p = b.floatChannelData![c]
            for i in 0..<Int(b.frameLength) { pico = max(pico, abs(p[i])) }
        }
        picoTotal = max(picoTotal, pico)
        try escribir(b)
    }

    private func escribir(_ b: AVAudioPCMBuffer) throws {
        if let limite {
            b.frameLength = AVAudioFrameCount(max(0, min(Int64(b.frameLength), limite - cuadros)))
        }
        if b.frameLength > 0 {
            if cuadrosParte + Int64(b.frameLength) > maxParte { try abrir(siguienteParte()) }
            try archivo?.write(from: b)
            cuadros += Int64(b.frameLength)
            cuadrosParte += Int64(b.frameLength)
        }
        if let limite, cuadros >= limite { avisar(nil) }
    }

    private func siguienteParte() -> URL {
        let nombre = base.deletingPathExtension().lastPathComponent
        return urlLibre(carpeta: base.deletingLastPathComponent(),
                        nombre: "\(nombre) (parte \(urls.count + 1))", ext: base.pathExtension)
    }

    private func silencio(_ total: Int64) throws {
        var faltan = total
        if let limite { faltan = min(faltan, limite - cuadros) }
        while faltan > 0 {
            let n = AVAudioFrameCount(min(faltan, 48_000))
            let b = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: n)!
            b.frameLength = n
            for c in 0..<2 { b.floatChannelData![c].update(repeating: 0, count: Int(n)) }
            try escribir(b)
            faltan -= Int64(n)
        }
    }

    private func avisar(_ error: String?) {
        guard !avisado else { return }
        avisado = true
        alTerminar(error)
    }

    private func fallar(_ e: Error) {
        archivo?.close()
        archivo = nil
        avisar("No se pudo seguir escribiendo: \(e.localizedDescription)")
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        cola.async { self.avisar("macOS detuvo la captura: \(error.localizedDescription)") }
    }

    /// Pico desde la última consulta (0...1).
    func leerPico() -> Float { cola.sync { defer { pico = 0 }; return pico } }

    /// Cierra el archivo; completa con silencio si la fuente dejó de enviar audio antes de `fin`.
    func cerrar(fin: CMTime) -> (urls: [URL], segundos: Double, pico: Float) {
        cola.sync {
            if archivo != nil, let inicio {
                let objetivo = Int64((fin - inicio).seconds * frecuencia)
                let falta = objetivo - cuadros
                if falta > 24_000 { do { try silencio(falta) } catch { fallar(error) } }
            }
            archivo?.close()
            archivo = nil
            return (urls, Double(cuadros) / frecuencia, picoTotal)
        }
    }

    func usa(_ u: URL) -> Bool {
        cola.sync { urls.contains { $0.resolvingSymlinksInPath().path == u.resolvingSymlinksInPath().path } }
    }

    func descartar() {
        cola.sync {
            archivo?.close()
            archivo = nil
            urls.forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }
}

/// Quita del nombre lo que macOS no admite o convertiría el archivo en oculto. Vacío si no queda nada.
func nombreValido(_ s: String) -> String {
    let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        .components(separatedBy: .controlCharacters).joined()
    return n.hasPrefix(".") ? "_" + n : n
}

/// Primer nombre disponible: nunca se sobrescribe un archivo.
func urlLibre(carpeta: URL, nombre: String, ext: String) -> URL {
    var u = carpeta.appendingPathComponent("\(nombre).\(ext)")
    var n = 2
    while FileManager.default.fileExists(atPath: u.path) {
        u = carpeta.appendingPathComponent("\(nombre) \(n).\(ext)")
        n += 1
    }
    return u
}
