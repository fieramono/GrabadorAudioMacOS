// grabar: graba el audio del sistema (macOS 15+) sin pérdida, sin drivers.
// Compilar: swiftc -O -swift-version 5 grabar.swift -o grabar
import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

let uso = """
Uso: grabar [archivo] [-t segundos]

  archivo       .wav (24 bits), .flac (24 bits) o .caf (flotante de 32 bits).
                Sin archivo: ~/Music/Grabacion <fecha>.wav
  -t segundos   Se detiene solo al cumplirse ese tiempo.
  -h            Muestra esta ayuda.

Detén la grabación con Ctrl+C.
"""

func aviso(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func fallar(_ s: String) -> Never { aviso("Error: " + s); exit(1) }

let frecuencia = 48_000.0

final class Grabador: NSObject, SCStreamOutput, SCStreamDelegate {
    let cola = DispatchQueue(label: "grabar.audio")
    private var archivo: AVAudioFile?
    private let formato = AVAudioFormat(standardFormatWithSampleRate: frecuencia, channels: 2)!
    private var inicio: CMTime?
    private(set) var cuadros: AVAudioFramePosition = 0
    private(set) var picoTotal: Float = 0
    private var picoReciente: Float = 0
    var alFallar: ((String) -> Void)?

    init(url: URL) throws {
        var ajustes: [String: Any] = [AVSampleRateKey: frecuencia, AVNumberOfChannelsKey: 2]
        switch url.pathExtension.lowercased() {
        case "flac":
            ajustes[AVFormatIDKey] = kAudioFormatFLAC
            ajustes[AVEncoderBitDepthHintKey] = 24
        case "caf":
            ajustes[AVFormatIDKey] = kAudioFormatLinearPCM
            ajustes[AVLinearPCMBitDepthKey] = 32
            ajustes[AVLinearPCMIsFloatKey] = true
        default:
            ajustes[AVFormatIDKey] = kAudioFormatLinearPCM
            ajustes[AVLinearPCMBitDepthKey] = 24
            ajustes[AVLinearPCMIsFloatKey] = false
            ajustes[AVLinearPCMIsBigEndianKey] = false
        }
        archivo = try AVAudioFile(forWriting: url, settings: ajustes,
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of tipo: SCStreamOutputType) {
        guard tipo == .audio, sb.isValid, sb.numSamples > 0, let archivo else { return }
        do {
            // Si el sistema deja huecos, se rellenan con silencio para conservar la duración real.
            let pts = sb.presentationTimeStamp
            if inicio == nil { inicio = pts }
            let esperado = AVAudioFramePosition(((pts - inicio!).seconds * frecuencia).rounded())
            if esperado - cuadros > 480 { try escribirSilencio(esperado - cuadros, en: archivo) }

            try sb.withAudioBufferList { lista, _ in
                guard let desc = sb.formatDescription?.audioStreamBasicDescription,
                      desc.mSampleRate == frecuencia, desc.mChannelsPerFrame == 2,
                      let origen = AVAudioFormat(standardFormatWithSampleRate: desc.mSampleRate, channels: 2),
                      let buf = AVAudioPCMBuffer(pcmFormat: origen, bufferListNoCopy: lista.unsafePointer)
                else { throw NSError(domain: "grabar", code: 1, userInfo:
                    [NSLocalizedDescriptionKey: "formato de audio inesperado"]) }
                for c in 0..<2 {
                    let p = buf.floatChannelData![c]
                    for i in 0..<Int(buf.frameLength) { picoReciente = max(picoReciente, abs(p[i])) }
                }
                picoTotal = max(picoTotal, picoReciente)
                try archivo.write(from: buf)
                cuadros += AVAudioFramePosition(buf.frameLength)
            }
        } catch {
            self.archivo = nil
            alFallar?("no se pudo escribir el audio: \(error.localizedDescription)")
        }
    }

    private func escribirSilencio(_ total: AVAudioFramePosition, en archivo: AVAudioFile) throws {
        var faltan = total
        while faltan > 0 {
            let n = AVAudioFrameCount(min(faltan, 48_000))
            let b = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: n)!
            b.frameLength = n
            for c in 0..<2 { b.floatChannelData![c].update(repeating: 0, count: Int(n)) }
            try archivo.write(from: b)
            faltan -= AVAudioFramePosition(n)
            cuadros += AVAudioFramePosition(n)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        alFallar?("macOS detuvo la captura: \(error.localizedDescription)")
    }

    func estado() -> String {
        cola.sync {
            let s = Int(Double(cuadros) / frecuencia)
            let db = picoReciente > 0 ? String(format: "%6.1f dB", 20 * log10(picoReciente)) : "silencio "
            picoReciente = 0
            return String(format: "%02d:%02d:%02d  nivel %@", s / 3600, s / 60 % 60, s % 60, db)
        }
    }

    func cerrar() -> (segundos: Double, pico: Float) {
        cola.sync {
            archivo?.close()
            archivo = nil
            return (Double(cuadros) / frecuencia, picoTotal)
        }
    }
}

// MARK: - Argumentos

var ruta: String?
var duracion: Double?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-h", "--help": print(uso); exit(0)
    case "-t":
        guard !args.isEmpty, let d = Double(args.removeFirst()), d > 0, d.isFinite, d < 1e8
        else { fallar("-t necesita un número de segundos mayor que 0") }
        duracion = d
    default:
        if a.hasPrefix("-") || ruta != nil { fallar("argumento no reconocido: \(a)\n\n\(uso)") }
        ruta = a
    }
}

let url: URL
if let ruta {
    var u = URL(fileURLWithPath: (ruta as NSString).expandingTildeInPath)
    if u.pathExtension.isEmpty { u.appendPathExtension("wav") }
    url = u
} else {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music/Grabacion \(f.string(from: Date())).wav")
}
guard ["wav", "flac", "caf"].contains(url.pathExtension.lowercased()) else { fallar("usa .wav, .flac o .caf") }
guard !FileManager.default.fileExists(atPath: url.path) else { fallar("ya existe \(url.path)") }

guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
    fallar("""
    falta el permiso de grabación.
    Ve a Ajustes del Sistema > Privacidad y seguridad > Grabación de pantalla y audio del sistema,
    activa tu app de terminal, ciérrala por completo y vuelve a intentarlo.
    """)
}

// MARK: - Grabación

let (eventos, emisor) = AsyncStream<String?>.makeStream() // nil = fin normal; texto = error
var fuentes: [DispatchSourceSignal] = []
nonisolated(unsafe) var iniciado = false
nonisolated(unsafe) var archivoCreado = false
for s in [SIGINT, SIGTERM, SIGHUP] {
    signal(s, SIG_IGN)
    let f = DispatchSource.makeSignalSource(signal: s, queue: .global())
    f.setEventHandler {
        if iniciado { emisor.yield(nil); return }
        // Aún no arranca la captura: salir ya, sin dejar un archivo vacío.
        if archivoCreado { try? FileManager.default.removeItem(at: url) }
        exit(130)
    }
    f.resume()
    fuentes.append(f)
}

func grabar(limite: Double?) async throws {
    let contenido = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let pantalla = contenido.displays.first else { fallar("no se encontró ninguna pantalla activa") }

    let conf = SCStreamConfiguration()
    conf.capturesAudio = true
    conf.sampleRate = Int(frecuencia)
    conf.channelCount = 2
    conf.excludesCurrentProcessAudio = true
    // ScreenCaptureKit exige video: se pide el mínimo y se descarta.
    conf.width = 2
    conf.height = 2
    conf.minimumFrameInterval = CMTime(value: 1, timescale: 1)

    let grabador = try Grabador(url: url)
    archivoCreado = true
    grabador.alFallar = { emisor.yield($0) }
    let filtro = SCContentFilter(display: pantalla, excludingApplications: [], exceptingWindows: [])
    let stream = SCStream(filter: filtro, configuration: conf, delegate: grabador)
    try stream.addStreamOutput(grabador, type: .audio, sampleHandlerQueue: grabador.cola)
    do { try await stream.startCapture() } catch {
        _ = grabador.cerrar()
        try? FileManager.default.removeItem(at: url)
        throw error
    }

    iniciado = true
    aviso("Grabando en \(url.path)\nCtrl+C para detener.")
    if let limite {
        DispatchQueue.global().asyncAfter(deadline: .now() + limite) { emisor.yield(nil) }
    }
    let reloj = DispatchSource.makeTimerSource(queue: .global())
    if isatty(STDERR_FILENO) == 1 {
        reloj.schedule(deadline: .now() + 0.5, repeating: 0.5)
        reloj.setEventHandler {
            FileHandle.standardError.write(Data("\r\u{1B}[K\(grabador.estado())".utf8))
        }
    }
    reloj.resume()

    var fallo: String?
    for await e in eventos { fallo = e; break }
    reloj.cancel()
    try? await stream.stopCapture()
    let r = grabador.cerrar()

    aviso(String(format: "\nGuardado: %.1f s en %@", r.segundos, url.path))
    if r.pico == 0 { aviso("Aviso: solo se grabó silencio. ¿Había algo sonando?") }
    if let fallo { fallar(fallo) }
}

do { try await grabar(limite: duracion) } catch { fallar(error.localizedDescription) }
