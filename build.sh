#!/usr/bin/env bash
# =============================================================================
#  build.sh — Build Autoclicker.app (PyInstaller, sin Apple Developer ID)
#
#  Firma la app con un certificado local y estable. Esto es lo que permite que
#  el permiso de Accesibilidad sobreviva a los rebuilds: la firma ad-hoc usa el
#  cdhash como "designated requirement", y el cdhash cambia en cada build, así
#  que macOS considera que es otra app. Con un certificado propio el requisito
#  es "identifier + certificate root", que no cambia entre builds.
#
#  Uso:
#    ./build.sh                       # pregunta si copiar a /Applications
#    ./build.sh --copy                # compila y copia a /Applications
#    ./build.sh --no-copy             # deja solo dist/Autoclicker.app
#    ./build.sh --reset-permissions   # borra el permiso TCC (requiere FDA)
#    ./build.sh --python /ruta/python # fuerza un intérprete concreto
#    ./build.sh --help
# =============================================================================

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; NC='\033[0m'

info()    { echo -e "${BLUE}ℹ️  $*${NC}"; }
success() { echo -e "${GREEN}✅  $*${NC}"; }
warn()    { echo -e "${YELLOW}⚠️   $*${NC}"; }
error()   { echo -e "${RED}❌  $*${NC}"; exit 1; }

APP_NAME="Autoclicker"
BUNDLE_ID="com.personal.autoclicker"
SPEC_FILE="Autoclicker.spec"
DIST_DIR="dist"
BUILD_DIR="build"
APP_PATH="${DIST_DIR}/${APP_NAME}.app"
DEST_APP="/Applications/${APP_NAME}.app"
LAUNCH_AGENT_PLIST="$HOME/Library/LaunchAgents/${BUNDLE_ID}.plist"

# Firma local (certificado autofirmado + keychain dedicado)
SIGN_ID="Autoclicker Local Dev"
SIGN_PASS="autoclicker-local"
SIGN_DIR="$HOME/Library/Application Support/Autoclicker"
SIGN_KEYCHAIN="$SIGN_DIR/autoclicker-sign.keychain-db"
SIGN_P12="$SIGN_DIR/cert.p12"
SIGN_CERT="$SIGN_DIR/cert.pem"
SIGN_KEY="$SIGN_DIR/key.pem"
SIGN_CNF="$SIGN_DIR/openssl.cnf"

COPY_MODE="ask"          # ask | yes | no
RESET_PERMISSIONS=0
PYTHON_OVERRIDE=""

usage() {
    sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --copy)              COPY_MODE="yes" ;;
        --no-copy)           COPY_MODE="no" ;;
        --reset-permissions) RESET_PERMISSIONS=1 ;;
        --python)
            [[ $# -ge 2 ]] || error "--python necesita una ruta."
            PYTHON_OVERRIDE="$2"; shift ;;
        -h|--help)           usage; exit 0 ;;
        *)                   error "Opción desconocida: $1 (usa --help)" ;;
    esac
    shift
done

cd "$(dirname "$0")"

echo ""
echo -e "${BLUE}╔══════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║      Autoclicker — Build Script          ║${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════╝${NC}"
echo ""

# ─── 1. Elegir un Python con pyobjc/pynput funcionales ──────────────────────
python_ok() {
    "$1" - <<'PY' >/dev/null 2>&1
import sys
if sys.version_info < (3, 9):
    sys.exit(1)
import objc, Cocoa, Quartz, pynput  # noqa: F401
PY
}

python_version_ok() {
    "$1" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' >/dev/null 2>&1
}

candidates=()
[[ -n "$PYTHON_OVERRIDE" ]] && candidates+=("$PYTHON_OVERRIDE")
candidates+=(
    "/usr/local/bin/python3"
    "/opt/homebrew/bin/python3"
    "python3"
    "python3.13" "python3.12" "python3.11" "python3.10" "python3.9"
)

info "Buscando un intérprete con pyobjc/pynput funcionando..."
PYTHON=""
for c in "${candidates[@]}"; do
    p="$(command -v "$c" 2>/dev/null || true)"
    [[ -n "$p" ]] || continue
    if python_ok "$p"; then
        PYTHON="$p"
        break
    fi
done

if [[ -z "$PYTHON" ]]; then
    warn "Ningún intérprete tiene pyobjc/pynput funcionales. Intentando instalar..."
    for c in "${candidates[@]}"; do
        p="$(command -v "$c" 2>/dev/null || true)"
        [[ -n "$p" ]] || continue
        python_version_ok "$p" || continue
        info "Instalando dependencias en $p ..."
        "$p" -m pip install --upgrade pyobjc pynput pyinstaller >/dev/null 2>&1 || true
        if python_ok "$p"; then
            PYTHON="$p"
            break
        fi
    done
fi

if [[ -z "$PYTHON" ]]; then
    error "No hay ningún Python 3.9+ con pyobjc/pynput que funcione.
   Instala Python desde python.org y ejecuta:
     /usr/local/bin/python3 -m pip install pyobjc pynput pyinstaller
   O indica el intérprete manualmente:
     ./build.sh --python /ruta/a/python3"
fi

if ! "$PYTHON" -c "import PyInstaller" >/dev/null 2>&1; then
    warn "Instalando PyInstaller en $PYTHON ..."
    "$PYTHON" -m pip install pyinstaller || error "No se pudo instalar PyInstaller."
fi

command -v codesign >/dev/null 2>&1 || error "codesign no encontrado. Ejecuta: xcode-select --install"
command -v security >/dev/null 2>&1 || error "security no encontrado."

success "Python OK: $PYTHON ($("$PYTHON" --version 2>&1))"

# ─── 2. Descargar Launch Agent anterior si existe ────────────────────────────
if [ -f "$LAUNCH_AGENT_PLIST" ]; then
    info "Descargando Launch Agent anterior..."
    launchctl bootout "gui/$(id -u)/${BUNDLE_ID}" 2>/dev/null || \
    launchctl unload "$LAUNCH_AGENT_PLIST" 2>/dev/null || true
    rm -f "$LAUNCH_AGENT_PLIST"
    success "Launch Agent anterior eliminado"
fi

# ─── 3. Limpiar builds anteriores ───────────────────────────────────────────
info "Limpiando builds anteriores..."
rm -rf "$BUILD_DIR" "$DIST_DIR"
success "Limpieza OK"

# ─── 4. Compilar ────────────────────────────────────────────────────────────
info "Compilando con PyInstaller (modo onedir)..."
"$PYTHON" -m PyInstaller "$SPEC_FILE" --noconfirm
[ -d "$APP_PATH" ] || error "Compilación fallida: no se encontró $APP_PATH"
success "Compilación OK"

# ─── 5. Preparar certificado local de firma ─────────────────────────────────
# Solo se crea una vez; a partir de ahí se reutiliza en todos los builds.
prepare_signing_identity() {
    if [[ -f "$SIGN_KEYCHAIN" ]]; then
        security unlock-keychain -p "$SIGN_PASS" "$SIGN_KEYCHAIN" 2>/dev/null || true
        if security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -q "$SIGN_ID"; then
            return 0
        fi
        security delete-keychain "$SIGN_KEYCHAIN" 2>/dev/null || true
    fi

    info "Creando certificado local de firma (solo la primera vez)..."
    mkdir -p "$SIGN_DIR"
    chmod 700 "$SIGN_DIR"

    if [[ ! -f "$SIGN_CERT" || ! -f "$SIGN_KEY" ]]; then
        cat > "$SIGN_CNF" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no

[dn]
CN = Autoclicker Local Dev
O = Autoclicker
C = US

[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF
        # /usr/bin/openssl (LibreSSL) produce un PKCS#12 que Security.app importa
        /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
            -keyout "$SIGN_KEY" -out "$SIGN_CERT" -config "$SIGN_CNF" >/dev/null 2>&1 \
            || return 1
        chmod 600 "$SIGN_KEY" "$SIGN_CERT"
    fi

    /usr/bin/openssl pkcs12 -export -inkey "$SIGN_KEY" -in "$SIGN_CERT" \
        -out "$SIGN_P12" -passout "pass:${SIGN_PASS}" >/dev/null 2>&1 || return 1

    security create-keychain -p "$SIGN_PASS" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || return 1
    security set-keychain-settings -lut 21600 "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
    security unlock-keychain -p "$SIGN_PASS" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
    security import "$SIGN_P12" -k "$SIGN_KEYCHAIN" -P "$SIGN_PASS" \
        -T /usr/bin/codesign -A >/dev/null 2>&1 || return 1
    # Sin esto codesign falla con errSecInternalComponent
    security set-key-partition-list -S apple-tool:,apple:,codesign: \
        -s -k "$SIGN_PASS" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true

    security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -q "$SIGN_ID"
}

sign_adhoc() {
    local internal_dir="${APP_PATH}/Contents/MacOS/_internal"
    if [ -d "$internal_dir" ]; then
        find "$internal_dir" \( -name "*.so" -o -name "*.dylib" \) -print0 |
            while IFS= read -r -d '' f; do
                codesign --force --sign "-" "$f" >/dev/null 2>&1 || true
            done
        find "$internal_dir" -name "Python" -type f -print0 |
            while IFS= read -r -d '' f; do
                codesign --force --sign "-" "$f" >/dev/null 2>&1 || true
            done
    fi
    codesign --force --deep --sign "-" "$APP_PATH" >/dev/null 2>&1 || true
}

sign_with_identity() {
    find "$APP_PATH" -type f \( -name "*.so" -o -name "*.dylib" \) -print0 |
        while IFS= read -r -d '' f; do
            codesign --keychain "$SIGN_KEYCHAIN" --force --sign "$SIGN_ID" "$f" \
                >/dev/null 2>&1 || true
        done
    find "$APP_PATH" -type f -name "Python" -print0 |
        while IFS= read -r -d '' f; do
            codesign --keychain "$SIGN_KEYCHAIN" --force --sign "$SIGN_ID" "$f" \
                >/dev/null 2>&1 || true
        done
    codesign --keychain "$SIGN_KEYCHAIN" --force --deep --sign "$SIGN_ID" "$APP_PATH" \
        >/dev/null 2>&1 || return 1
    codesign --verify --deep --strict "$APP_PATH" >/dev/null 2>&1
}

SIGN_MODE="adhoc"
if prepare_signing_identity; then
    info "Firmando con certificado local estable..."
    if sign_with_identity; then
        SIGN_MODE="cert"
        success "Firma estable OK (los permisos se conservan entre builds)"
    else
        warn "La firma con certificado falló; usando firma ad-hoc."
        warn "En ese caso macOS pedirá permisos de nuevo en cada build."
    fi
else
    warn "No se pudo crear/usar el certificado local; usando firma ad-hoc."
    warn "En ese caso macOS pedirá permisos de nuevo en cada build."
fi

if [[ "$SIGN_MODE" == "adhoc" ]]; then
    info "Firmando ad-hoc..."
    sign_adhoc
    success "Firma ad-hoc OK"
fi

# ─── 6. Quitar quarantine ────────────────────────────────────────────────────
info "Eliminando quarantine..."
xattr -rd com.apple.quarantine "$APP_PATH" 2>/dev/null || true
success "Quarantine eliminado"

# ─── 7. TCC (solo si se pide explícitamente) ────────────────────────────────
# NO se limpia por defecto: con la firma estable el permiso ya no se pierde.
if [[ $RESET_PERMISSIONS -eq 1 ]]; then
    info "Borrando permiso TCC de Accesibilidad..."
    TCC_USER_DB="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
    if [ -f "$TCC_USER_DB" ] && sqlite3 "$TCC_USER_DB" \
        "DELETE FROM access WHERE client='${BUNDLE_ID}';" 2>/dev/null; then
        success "Entrada TCC de usuario borrada (se pedirá permiso de nuevo)"
    else
        warn "No se pudo borrar TCC (requiere Acceso total al disco para Terminal)."
        warn "Alternativa manual: Ajustes → Privacidad y seguridad → Accesibilidad,"
        warn "quita Autoclicker con el botón – y vuelve a abrirlo."
    fi
fi

# ─── 8. Copiar a /Applications ───────────────────────────────────────────────
if [[ "$COPY_MODE" == "ask" ]]; then
    if [ -t 0 ]; then
        read -rp "¿Copiar a ${DEST_APP}? [s/N]: " COPY_CHOICE
        [[ "${COPY_CHOICE,,}" == "s" ]] && COPY_MODE="yes" || COPY_MODE="no"
    else
        COPY_MODE="no"
    fi
fi

if [[ "$COPY_MODE" == "yes" ]]; then
    if [ -d "$DEST_APP" ] && pgrep -f "${DEST_APP}/Contents/MacOS/${APP_NAME}" >/dev/null 2>&1; then
        info "Deteniendo la versión que está en ejecución..."
        pkill -f "${DEST_APP}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true
        sleep 1
    fi
    [ -d "$DEST_APP" ] && rm -rf "$DEST_APP"
    cp -R "$APP_PATH" /Applications/
    xattr -rd com.apple.quarantine "$DEST_APP" 2>/dev/null || true
    success "Copiado a ${DEST_APP}"
fi

# ─── Resumen ─────────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║          Build completado ✅              ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}"
echo ""
echo "  App:       ${APP_PATH}"
[[ "$COPY_MODE" == "yes" ]] && echo "  Instalada: ${DEST_APP}"
if [[ "$SIGN_MODE" == "cert" ]]; then
    echo "  Firma:     certificado local \"${SIGN_ID}\" (estable)"
    echo ""
    echo -e "${YELLOW}Permisos:${NC}"
    echo "  • Si ya diste el permiso a una build firmada con este certificado,"
    echo "    se reutiliza automáticamente: no tienes que hacer nada."
    echo "  • La primera vez (o si vienes de una build ad-hoc) macOS pedirá"
    echo "    Accesibilidad una vez; después se conserva entre rebuilds."
else
    echo "  Firma:     ad-hoc (el permiso se pierde en cada build)"
fi
echo ""
echo -e "${YELLOW}Al abrir la app sin permisos:${NC}"
echo "  1. macOS muestra el diálogo de Accesibilidad"
echo "  2. La app abre directamente Ajustes → Privacidad → Accesibilidad"
echo "  3. Activa el toggle de Autoclicker (no hace falta reiniciar)"
echo "  4. La app lo detecta sola en ≤2 s y queda lista"
echo ""
echo -e "${YELLOW}Log de la app:${NC}  ~/Documents/autoclicker_log.txt"
echo ""
echo -e "${YELLOW}Para desinstalar la persistencia:${NC}"
echo "  launchctl bootout gui/$(id -u)/${BUNDLE_ID} 2>/dev/null"
echo "  rm -f \"${LAUNCH_AGENT_PLIST}\""
echo ""
echo -e "${YELLOW}Para borrar el certificado local de firma:${NC}"
echo "  security delete-keychain \"${SIGN_KEYCHAIN}\""
echo ""
