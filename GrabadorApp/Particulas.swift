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

    /// `luz` aclara los colores para que destaquen sobre fondos oscuros.
    func dibujar(en ctx: GraphicsContext, calor: Double = 0, luz: Double = 0) {
        for t in 0..<Self.tonos {
            let h = (Double(t) + 0.5) / Double(Self.tonos) * 2, i = min(1, Int(h))
            var c = aurora[i] + (aurora[i + 1] - aurora[i]) * (h - Double(i))
            c += (rojo - c) * calor
            c += (1 - c) * luz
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

// MARK: - Esfera y ondas de grabación

/// Dónde están, dentro de la ventana, el hueco de la esfera y el de las ondas.
struct Huecos: PreferenceKey {
    enum Lugar { case esfera, ondas }
    static let defaultValue: [Lugar: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Lugar: Anchor<CGRect>], nextValue: () -> [Lugar: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func hueco(_ l: Huecos.Lugar) -> some View {
        anchorPreference(key: Huecos.self, value: .bounds) { [l: $0] }
    }
}

/// Lo que cambia entre cuadros: nivel suavizado, giro de la esfera y avance del viaje.
@MainActor private final class Vuelo {
    static let duracion = 1.7
    var nivel = 0.0, calor = 0.0, giro = 0.0
    var avance = 0.0 // 0 = todo en la esfera, 1 = todo en las ondas
    private var ritmo = 0.45
    private var antes: Date?
    private var ultimoPanel: CGRect?

    /// Devuelve el panel de destino; al terminar de grabar ya no existe, pero los puntos aún salen de ahí.
    func avanzar(en ahora: Date, a nivelReal: Double, saturado: Bool, panel: CGRect?, pensando: Bool, quieto: Bool) -> CGRect? {
        let meta = panel == nil ? 0.0 : 1.0
        if let panel { ultimoPanel = panel }
        // Al abrir la ventana con una grabación en curso, los puntos ya están en su sitio.
        if antes == nil || quieto { avance = meta }
        let dt = min(0.1, max(0, ahora.timeIntervalSince(antes ?? ahora)))
        antes = ahora
        nivel += (nivelReal - nivel) * min(1, dt * (nivelReal > nivel ? 14 : 5))
        calor += ((saturado ? 1 : 0) - calor) * min(1, dt * (saturado ? 18 : 3))
        ritmo += ((pensando ? 3.5 : 0.45) - ritmo) * min(1, dt * 4)
        if !quieto { giro += dt * ritmo }
        let paso = dt / Self.duracion
        avance += max(-paso, min(paso, meta - avance))
        return ultimoPanel
    }
}

/// Los mismos puntos forman la esfera en reposo y las ondas al grabar.
struct PolvoViajero: View {
    let nivel: Nivel
    let esfera: CGRect
    let panel: CGRect?
    let pensando: Bool
    @Environment(\.accessibilityReduceMotion) private var sinMovimiento
    @Environment(\.appearsActive) private var activa
    @Environment(\.colorScheme) private var esquema
    @State private var vuelo = Vuelo()
    @State private var volando = false

    private struct Mota {
        let x, desvio, brillo, fase: Double; let capa: Int // en las ondas
        let altura, angulo, capaExterior: Double           // en la esfera
        let retraso, curva: Double                         // en el viaje
    }
    private static let motas: [Mota] = {
        var a = Azar(s: 77)
        return (0..<1300).map { i in
            let altura = 1 - 2 * (Double(i) + 0.5) / 1300
            return Mota(x: a.uno(), desvio: (a.uno() + a.uno() + a.uno() - 1.5) / 1.5, brillo: a.uno(),
                        fase: a.uno() * 2 * .pi, capa: Int(a.uno() * 4),
                        // Ángulo áureo para un reparto parejo, con algo de azar para que parezca polvo.
                        altura: max(-1, min(1, altura + (a.uno() - 0.5) * 0.06)),
                        angulo: Double(i) * 2.399963 + (a.uno() - 0.5) * 0.25,
                        capaExterior: i % 7 == 0 ? 0.04 + a.uno() * 0.16 : 0,
                        retraso: 0.75 * a.uno() + 0.125 * (1 + altura), curva: a.uno() * 2 - 1)
        }
    }()

    /// En reposo y en segundo plano la esfera se detiene para no gastar energía.
    private var pausada: Bool { panel == nil && !pensando && !volando && (!activa || sinMovimiento) }

    var body: some View {
        // El reloj marca los redibujos y `nivel` solo se lee: observarlo los duplicaría.
        TimelineView(.animation(minimumInterval: sinMovimiento ? 0.1 : volando ? 1 / 60 : 1 / 30, paused: pausada)) { linea in
            let destino = vuelo.avanzar(en: linea.date, a: nivel.valor * nivel.valor, saturado: nivel.saturado,
                                        panel: panel, pensando: pensando, quieto: sinMovimiento)
            let zona = zona(destino)
            Canvas { ctx, _ in
                ctx.translateBy(x: -zona.minX, y: -zona.minY)
                dibujar(ctx, destino, tiempo: sinMovimiento ? 2
                    : linea.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            }
            .frame(width: zona.width, height: zona.height)
            .accessibilityElement()
            .accessibilityLabel("Nivel de audio")
            .accessibilityValue(nivel.saturado ? "Volumen al máximo" : "\(Int(nivel.valor * 100)) %")
            .accessibilityHidden(panel == nil)
            .offset(x: zona.minX, y: zona.minY)
        }
        .allowsHitTesting(false)
        .task(id: panel == nil) {
            volando = true
            try? await Task.sleep(for: .seconds(Vuelo.duracion + 0.3))
            if !Task.isCancelled { volando = false }
        }
    }

    /// Solo se dibuja el área ocupada; toda la ventana hace falta únicamente durante el viaje.
    private func zona(_ destino: CGRect?) -> CGRect {
        let e = esfera.insetBy(dx: -10, dy: -10)
        guard let destino, vuelo.avance > 0 else { return e }
        return vuelo.avance >= 1 ? destino : e.union(destino).insetBy(dx: -20, dy: -20)
    }

    private func dibujar(_ ctx: GraphicsContext, _ destino: CGRect?, tiempo t: Double) {
        let p = vuelo.avance, lv = vuelo.nivel
        let radio = min(esfera.width, esfera.height) / 2 * 0.8
        if p < 1 { // halo de la esfera
            let c = CGPoint(x: esfera.midX, y: esfera.midY), r = radio * (1.42 + 0.05 * sin(t * 1.3))
            let tonos = aurora.map { Color(red: $0.x, green: $0.y, blue: $0.z) }, f = 1 - p
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                     with: .radialGradient(Gradient(colors: [tonos[0].opacity(0.75 * f), tonos[1].opacity(0.55 * f),
                                                              tonos[2].opacity(0.25 * f), tonos[2].opacity(0)]),
                                           center: c, startRadius: 0, endRadius: r))
        }
        var polvo = Polvo()
        for m in Self.motas {
            // Cada punto sale a su tiempo: el conjunto se deshilacha en vez de moverse en bloque.
            let q = max(0, min(1, p * 1.8 - m.retraso * 0.8)), e = q * q * (3 - 2 * q)
            var a = (x: 0.0, y: 0.0, radio: 0.0, u: 0.0, brillo: 0.0), b = a
            if e < 1 {
                // Esfera que gira, inclinada, con una ondulación suave en la superficie.
                let r = radio * (1 + m.capaExterior + 0.025 * sin(m.altura * 5 + t * 1.6))
                let anillo = (1 - m.altura * m.altura).squareRoot(), g = m.angulo + vuelo.giro
                let x = anillo * cos(g), z0 = anillo * sin(g)
                let y = m.altura * 0.94 - z0 * 0.34, z = m.altura * 0.34 + z0 * 0.94
                let cerca = (z + 1) / 2
                a = (esfera.midX + x * r, esfera.midY + y * r, 0.35 + cerca * 0.5 + m.brillo * 0.2,
                     (x + y * 0.5 + 1.2) / 2.4, (0.2 + 0.8 * cerca) * (m.capaExterior > 0 ? 0.6 : 1))
            }
            if e > 0, let d = destino {
                let k = Double(m.capa)
                let u = (m.x + t * 0.012 * (1 + k * 0.4)).truncatingRemainder(dividingBy: 1)
                let borde = pow(sin(.pi * u), 1.4)
                let alto = (0.05 + lv * 0.85) * d.height * 0.42 * borde
                let y = sin(u * (7 + k * 2.3) + t * (1.5 + k * 0.35) + k * 1.7) * alto * (1 - k * 0.17)
                    + m.desvio * (3 + lv * 20) * borde + sin(t * 2 + m.fase) * 1.2
                b = (d.minX + u * d.width, d.midY + y, 0.5 + m.brillo * 0.9, u,
                     (0.2 + 0.7 * m.brillo) * min(1, borde * 2))
            }
            if e <= 0 { polvo.punto(a.x, a.y, radio: a.radio, u: a.u, brillo: a.brillo); continue }
            if e >= 1 { polvo.punto(b.x, b.y, radio: b.radio, u: b.u, brillo: b.brillo); continue }
            // Trayecto en arco, con un remolino propio de cada punto que se apaga al llegar.
            let dx = b.x - a.x, dy = b.y - a.y, arco = sin(.pi * e)
            let desvio = arco * (0.10 + 0.16 * m.curva), vuelta = m.fase + e * 5
            polvo.punto(a.x + dx * e + dy * desvio + cos(vuelta) * arco * 9,
                        a.y + dy * e - dx * desvio + sin(vuelta) * arco * 9,
                        radio: a.radio + (b.radio - a.radio) * e + arco * 0.45, u: a.u + (b.u - a.u) * e,
                        brillo: min(1, a.brillo + (b.brillo - a.brillo) * e + arco * 0.4))
        }
        polvo.dibujar(en: ctx, calor: vuelo.calor, luz: esquema == .dark ? 0.3 - 0.15 * p : 0)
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
