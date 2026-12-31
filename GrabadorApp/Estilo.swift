import SwiftUI

/// Escala tipográfica de la app, de mayor a menor importancia.
extension Font {
    static let cifra = Font.system(size: 54, weight: .light, design: .rounded).monospacedDigit()
    static let titulo = Font.system(size: 26, weight: .bold)
    static let posicion = Font.system(size: 24, weight: .light, design: .rounded).monospacedDigit()
    static let seccion = Font.system(size: 14, weight: .semibold)
    static let destacado = Font.system(size: 13, weight: .medium)
    static let detalle = Font.system(size: 12)
}

/// Liquid Glass existe desde macOS 26 (Xcode 26); antes se usan materiales translúcidos.
extension View {
    /// Ventana translúcida: deja ver, difuminado, lo que hay detrás, también en segundo plano.
    func ventanaDeCristal() -> some View {
        containerBackground(.thinMaterial.materialActiveAppearance(.active), for: .window)
    }

    @ViewBuilder func tarjetaDeCristal(radio: CGFloat = 16) -> some View {
        let forma = RoundedRectangle(cornerRadius: radio, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: forma)
        } else { materialDeCristal(forma) }
        #else
        materialDeCristal(forma)
        #endif
    }

    private func materialDeCristal(_ forma: RoundedRectangle) -> some View {
        background(.ultraThinMaterial, in: forma)
            .overlay(forma.strokeBorder(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false))
    }

    @ViewBuilder func botonDeCristal() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
        #else
        buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder func botonPrincipal() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
        #else
        buttonStyle(.borderedProminent)
        #endif
    }
}

/// El rojo va solo en el ícono: sobre cristal, un texto rojo se pierde según lo que haya detrás.
struct MensajeDeError: View {
    let texto: String
    var body: some View {
        Label { Text(texto).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        .font(.destacado)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .tarjetaDeCristal()
    }
}
