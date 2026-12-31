# Grabador de audio para macOS

Graba en alta calidad lo que suena en tu Mac: todo el sistema o una sola app. No necesita drivers de audio virtuales como BlackHole ni cambiar tu salida de sonido.

El repositorio incluye dos herramientas independientes:

- **Grabador.app**: una app con ventana de opciones y controles en la barra de menú.
- **grabar**: un comando para la terminal.

*English: a small native macOS app and command-line tool that record system audio to WAV, FLAC, CAF or M4A using ScreenCaptureKit, with no virtual audio driver. The interface is in Spanish.*

## Qué puede hacer la app

- Grabar todo el sistema o solo una app abierta.
- Guardar en estéreo a 48 kHz en cuatro formatos.
- Detenerse sola tras un tiempo fijo, o grabar hasta que tú la detengas.
- Seguir grabando con la ventana cerrada, con el tiempo visible en la barra de menú.
- Evitar que la Mac se duerma por inactividad mientras graba.
- Elegir nombre y carpeta sin sobrescribir nunca un archivo existente al grabar.
- Ver el volumen en vivo con ondas de partículas, que se ponen rojas si el sonido llega al máximo. Sus puntos salen volando de la esfera de la ventana al empezar y vuelven a ella al terminar.
- Usar una interfaz de cristal translúcido, en modo claro y oscuro: Liquid Glass en macOS 26 y materiales translúcidos en macOS 15.
- Recortar grabaciones, agregarles fade in y fade out con vista previa, y cambiarles el nombre.

| Formato | Calidad | Cuándo usarlo |
|---|---|---|
| WAV | 24 bits, sin pérdida | Máxima compatibilidad |
| FLAC | 24 bits, sin pérdida | Misma calidad con menos peso |
| CAF | 32 bits flotante, sin pérdida | Para editar después |
| M4A | AAC a 256 kbps, con pérdida | Para compartir |

## Requisitos

- macOS 15 o posterior.
- Mac con Apple Silicon para la app.
- Xcode 16 o posterior para compilar. El desarrollo y las pruebas se hicieron con Xcode 26 en macOS 26.

No hay una versión ya compilada para descargar: se compila desde el código.

## Instalar la app

```bash
git clone https://github.com/fieramono/GrabadorAudioMacOS.git
cd GrabadorAudioMacOS
./GrabadorApp/compilar.sh
mv Grabador.app /Applications/
open /Applications/Grabador.app
```

### Dar el permiso

La primera vez que pulses **Grabar**, macOS pedirá permiso:

1. Abre **Ajustes del Sistema > Privacidad y seguridad > Grabación de pantalla y audio del sistema**.
2. Activa **Grabador**.
3. Vuelve a la app y pulsa **Reabrir Grabador**.

macOS agrupa el audio del sistema con la grabación de pantalla, y por eso el permiso se llama así. La app descarta el video, solo guarda audio y no se conecta a internet.

## Usar la app

![Ventana de cristal durante una grabación, con el tiempo y las ondas de partículas](docs/grabando.png)

1. Elige la fuente, el formato, la duración, el nombre y la carpeta. Si dejas el nombre vacío, usa la fecha y la hora.
2. Pulsa **Grabar**.
3. Para terminar, pulsa **Detener** en la ventana o **Detener y guardar** en la barra de menú.

## Editar una grabación

![Editor con la forma de onda, los marcadores de recorte y los controles de fade](docs/editor.png)

1. Pulsa **Editar** al terminar de grabar, o **Editar otra grabación…** para abrir un archivo WAV, FLAC, CAF o M4A.
2. Arrastra los marcadores azules o escribe los tiempos de inicio y fin. También puedes mover la línea roja y pulsar **Empezar aquí** o **Terminar aquí**.
3. Ajusta la duración del fade in y del fade out.
4. Pulsa **Escuchar** para oír el resultado antes de guardarlo.
5. Si quieres otro nombre, haz clic en el que aparece arriba y escríbelo.
6. Pulsa **Guardar…**, o Enter en el nombre, y elige:
   - **Crear copia nueva** deja el original intacto. Si no cambiaste el nombre, agrega «(editado)».
   - **Reemplazar original** pone la versión editada en su lugar y envía el original a la Papelera. Si solo cambiaste el nombre, la opción es **Renombrar original** y el audio no se toca.

El resultado conserva el formato y la resolución del original. WAV, FLAC y CAF no pierden calidad; M4A se vuelve a comprimir.

## Usar el comando de terminal

Compílalo desde la carpeta del repositorio:

```bash
swiftc -O -swift-version 5 grabar.swift -o grabar
```

Ejemplos:

```bash
./grabar                              # ~/Music/Grabacion <fecha>.wav, hasta Ctrl+C
./grabar ~/Desktop/cancion.flac       # elige nombre y formato
./grabar ~/Desktop/cancion.wav -t 60  # se detiene a los 60 segundos
```

Admite `.wav`, `.flac` y `.caf`, y siempre graba todo el sistema. El permiso de macOS se le da a la app de terminal desde la que lo ejecutes.

## Limitaciones

- No graba el micrófono. En una llamada solo quedan las voces de los demás.
- Guardar en un formato sin pérdida no mejora una fuente comprimida, como un video de internet.
- En la app, un WAV de más de 4 horas se divide en varios archivos, por el límite de 4 GB del formato. El comando no lo divide: para grabaciones largas usa FLAC.
- El editor hace un solo recorte por archivo: no quita tramos de en medio ni une grabaciones.
- Cerrar la tapa de la Mac puede interrumpir la grabación.

## Problemas comunes

**La grabación solo tiene silencio.** Comprueba que algo estuviera sonando y que la fuente elegida sea la app correcta.

**macOS vuelve a pedir el permiso después de recompilar.** Si no tienes un certificado *Apple Development*, la app se firma de forma local y macOS puede tratar cada compilación como una app nueva. Si Grabador ya aparece activado en Ajustes pero no funciona, quítalo de la lista y vuelve a agregarlo.

**La captura no arranca.** Evita iniciar varias grabaciones a la vez y vuelve a intentarlo.

## Estructura del código

| Archivo | Contenido |
|---|---|
| `GrabadorApp/App.swift` | Interfaz en SwiftUI y control de la grabación |
| `GrabadorApp/Motor.swift` | Escritura del audio, límites y división en partes |
| `GrabadorApp/Edicion.swift` | Recorte, fades, vista previa y reemplazo seguro |
| `GrabadorApp/Editor.swift` | Ventana del editor |
| `GrabadorApp/Particulas.swift` | Esfera, ondas de grabación y onda del editor, hechas con partículas |
| `GrabadorApp/Estilo.swift` | Escala tipográfica y superficies de cristal |
| `GrabadorApp/icono.swift` | Genera el ícono de la app |
| `GrabadorApp/compilar.sh` | Compila, empaqueta y firma `Grabador.app` |
| `grabar.swift` | Comando de terminal, en un solo archivo |

## Uso responsable

Graba solo contenido que tengas derecho a grabar y avisa a los participantes antes de grabar una llamada. En muchos lugares es obligatorio.

## Contribuir

Los reportes de errores y las propuestas son bienvenidos en [Issues](https://github.com/fieramono/GrabadorAudioMacOS/issues). Incluye tu versión de macOS, el formato y la fuente que usaste.

## Licencia

[MIT](LICENSE) © 2026 Luis Navarro
