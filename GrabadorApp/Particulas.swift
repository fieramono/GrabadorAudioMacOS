import SwiftUI

/// Colores de la paleta Aurora: azul, violeta y rosa.
private let aurora: [SIMD3<Double>] = [[55, 138, 221], [127, 119, 221], [212, 83, 126]].map { $0 / 255 }
private let rojo = SIMD3<Double>(226, 75, 74) / 255

/// Generador con semilla fija: el polvo sale igual en cada apertura.
private struct Azar {
    var s: UInt64
    mutating func uno() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double(s >> 33) / Double(1 << 31)
    }
}

/// Agrupa los puntos por color y opacidad para dibujar miles con pocas operaciones.
private struct Polvo {
    private static let tonos = 24, brillos = 5
    private var grupos = [Path](repeating: Path(), count: tonos * brillos)
    private var grises = [Path](repeating: Path(), count: brillos)

    /// `u` recorre la paleta (0...1); nil dibuja en gris.
    mutating func punto(_ x: Double, _ y: Double, radio: Double, u: Double?, brillo: Double) {
        guard brillo > 0.03 else { return }
        let r = CGRect(x: x - radio, y: y - radio, width: radio * 2, height: radio * 2)
        let b = min(Self.brillos - 1, max(0, Int(brillo * Double(Self.brillos))))
        if let u {
            grupos[min(Self.tonos - 1, max(0, Int(u * Double(Self.tonos)))) * Self.brillos + b].addEllipse(in: r)
        } else { grises[b].addEllipse(in: r) }
    }

    func dibujar(en ctx: GraphicsContext, calor: Double = 0) {
        for t in 0..<Self.tonos {
            let h = (Double(t) + 0.5) / Double(Self.tonos) * 2, i = min(1, Int(h))
            var c = aurora[i] + (aurora[i + 1] - aurora[i]) * (h - Double(i))
            c += (rojo - c) * calor
            let color = Color(red: c.x, green: c.y, blue: c.z)
            for b in 0..<Self.brillos where !grupos[t * Self.brillos + b].isEmpty {
                ctx.fill(grupos[t * Self.brillos + b], with: .color(color.opacity((Double(b) + 0.6) / Double(Self.brillos))))
            }
        }
        for b in 0..<Self.brillos where !grises[b].isEmpty {
            ctx.fill(grises[b], with: .color(.secondary.opacity((Double(b) + 0.6) / Double(Self.brillos))))
        }
    }
}

// MARK: - Indicador de grabación

/// Suaviza el nivel entre cuadros: sube rápido y baja despacio.
@MainActor private final class Suavizado {
    var nivel = 0.0, calor = 0.0
    private var antes: Date?
    func avanzar(a objetivo: Double, saturado: Bool, en ahora: Date) {
        let dt = min(0.1, max(0, ahora.timeIntervalSince(antes ?? ahora)))
        antes = ahora
        nivel += (objetivo - nivel) * min(1, dt * (objetivo > nivel ? 14 : 5))
        calor += ((saturado ? 1 : 0) - calor) * min(1, dt * (saturado ? 18 : 3))
    }
}

struct OndasDePolvo: View {
    let nivel: Nivel
    @Environment(\.accessibilityReduceMotion) private var sinMovimiento
    @State private var suave = Suavizado()

    private struct Mota { let x, desvio, brillo, fase: Double; let capa: Int }
    private static let motas: [Mota] = {
        var a = Azar(s: 77)
        return (0..<1300).map { _ in
            Mota(x: a.uno(), desvio: (a.uno() + a.uno() + a.uno() - 1.5) / 1.5, brillo: a.uno(),
                 fase: a.uno() * 2 * .pi, capa: Int(a.uno() * 4))
        }
    }()

    var body: some View {
        // El reloj marca los redibujos y `nivel` solo se lee: observarlo los duplicaría.
        if sinMovimiento {
            TimelineView(.animation(minimumInterval: 0.1)) { _ in
                // Sin desplazamiento: solo cambia la altura.
                conDescripcion(Canvas { ctx, t in
                    dibujar(ctx, t, tiempo: 2, nivel: nivel.valor * nivel.valor, calor: nivel.saturado ? 1 : 0)
                })
            }
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { linea in
                conDescripcion(Canvas { ctx, t in
                    suave.avanzar(a: nivel.valor * nivel.valor, saturado: nivel.saturado, en: linea.date)
                    dibujar(ctx, t, tiempo: linea.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000),
                            nivel: suave.nivel, calor: suave.calor)
                })
            }
        }
    }

    private func conDescripcion(_ v: some View) -> some View {
        v.frame(height: 120)
            .accessibilityElement()
            .accessibilityLabel("Nivel de audio")
            .accessibilityValue(nivel.saturado ? "Volumen al máximo" : "\(Int(nivel.valor * 100)) %")
    }

    private func dibujar(_ ctx: GraphicsContext, _ s: CGSize, tiempo t: Double, nivel lv: Double, calor: Double) {
        var polvo = Polvo()
        for m in Self.motas {
            let k = Double(m.capa)
            let u = (m.x + t * 0.012 * (1 + k * 0.4)).truncatingRemainder(dividingBy: 1)
            let borde = pow(sin(.pi * u), 1.4)
            let alto = (0.05 + lv * 0.85) * s.height * 0.42 * borde
            let y = sin(u * (7 + k * 2.3) + t * (1.5 + k * 0.35) + k * 1.7) * alto * (1 - k * 0.17)
                + m.desvio * (3 + lv * 20) * borde + sin(t * 2 + m.fase) * 1.2
            polvo.punto(u * s.width, s.height / 2 + y, radio: 0.5 + m.brillo * 0.9, u: u,
                        brillo: (0.2 + 0.7 * m.brillo) * min(1, borde * 2))
        }
        polvo.dibujar(en: ctx, calor: calor)
    }
}

// MARK: - Onda del editor

struct OndaDePolvo: View {
    let picos: [Float]
    let edicion: Edicion
    let cuadros: Int64
    let animada: Bool
    @Environment(\.accessibilityReduceMotion) private var sinMovimiento

    private struct Mota { let x, y, brillo, fase: Double }
    private static let motas: [Mota] = {
        var a = Azar(s: 2026)
        let n = 6000
        return (0..<n).map { i in
            // Reparto parejo a lo ancho; un tercio va cerca del borde para que el contorno se lea bien.
            let s = a.uno(), lado = a.uno() < 0.5 ? -1.0 : 1.0
            let y = i % 3 != 0 ? pow(s, 0.8) : 1 - 0.15 * s
            return Mota(x: (Double(i) + a.uno()) / Double(n), y: y * lado, brillo: a.uno(), fase: a.uno() * 2 * .pi)
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animada || sinMovimiento)) { linea in
            Canvas { ctx, t in dibujar(ctx, t, tiempo: linea.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)) }
        }
    }

    private func dibujar(_ ctx: GraphicsContext, _ s: CGSize, tiempo t: Double) {
        guard !picos.isEmpty, cuadros > 0 else { return }
        var polvo = Polvo()
        // Pico de cada columna de 2 puntos: así no se pierde ningún golpe corto.
        let columnas = max(1, Int(s.width / 2)), total = picos.count
        let alturas = (0..<columnas).map { i -> Double in
            let a = i * total / columnas, b = min(total, max(a + 1, (i + 1) * total / columnas))
            return Double(picos[a..<b].max() ?? 0)
        }
        let largo = Double(max(1, edicion.cuadros)), vibra = animada && !sinMovimiento ? 0.8 : 0
        for m in Self.motas {
            let cuadro = Int64(m.x * Double(cuadros))
            let dentro = cuadro >= edicion.inicio && cuadro < edicion.fin
            var alto = min(1, alturas[min(columnas - 1, Int(m.x * Double(columnas)))])
            if dentro { alto *= Double(edicion.ganancia(cuadro)) } // el polvo muestra el efecto de los fades
            let y = m.y * max(1, alto * (s.height / 2 - 2)) + sin(t * 1.6 + m.fase) * vibra
            polvo.punto(m.x * s.width, s.height / 2 + y, radio: 0.5 + m.brillo * 0.7,
                        u: dentro ? Double(cuadro - edicion.inicio) / largo : nil,
                        brillo: dentro ? 0.35 + 0.6 * m.brillo : 0.1 + 0.3 * m.brillo)
        }
        polvo.dibujar(en: ctx)
    }
}
