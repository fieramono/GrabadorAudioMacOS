#!/bin/bash
# Compila Grabador.app junto a esta carpeta.
set -euo pipefail
cd "$(dirname "$0")"
APP="../Grabador.app"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/Grabador.app/Contents/"{MacOS,Resources}
C="$T/Grabador.app/Contents"
swift icono.swift "$T/Icono.iconset" & I=$!
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 Motor.swift Edicion.swift Particulas.swift Estilo.swift Editor.swift App.swift -o "$C/MacOS/Grabador"
wait $I
iconutil -c icns "$T/Icono.iconset" -o "$C/Resources/Icono.icns"
cat > "$C/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.grabador.audio</string>
<key>CFBundleName</key><string>Grabador</string>
<key>CFBundleExecutable</key><string>Grabador</string>
<key>CFBundleIconFile</key><string>Icono</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3</string>
<key>CFBundleVersion</key><string>4</string>
<key>CFBundleDevelopmentRegion</key><string>es</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# Con un certificado propio, macOS recuerda el permiso aunque se recompile; si no hay, firma local.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" "$T/Grabador.app"
codesign --verify --strict "$T/Grabador.app"
rm -rf "$APP"; mv "$T/Grabador.app" "$APP"
echo "Lista: $(cd .. && pwd)/Grabador.app (firma: ${ID:-local})"
