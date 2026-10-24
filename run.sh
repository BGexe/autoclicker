#!/usr/bin/env bash
# =============================================================================
#  run.sh — Ejecuta Autoclicker desde el código fuente (para depurar)
#
#  Busca un Python con pyobjc/pynput funcionales, porque en macOS el `python3`
#  del PATH puede apuntar a un entorno (Anaconda, pyenv...) con pyobjc roto.
#
#  Uso:
#    ./run.sh
#    ./run.sh --python /usr/local/bin/python3
# =============================================================================

set -euo pipefail

PYTHON_OVERRIDE=""
if [[ "${1:-}" == "--python" && -n "${2:-}" ]]; then
    PYTHON_OVERRIDE="$2"
fi

cd "$(dirname "$0")"

python_ok() {
    "$1" - <<'PY' >/dev/null 2>&1
import sys
if sys.version_info < (3, 9):
    sys.exit(1)
import objc, Cocoa, Quartz, pynput  # noqa: F401
PY
}

candidates=()
[[ -n "$PYTHON_OVERRIDE" ]] && candidates+=("$PYTHON_OVERRIDE")
candidates+=(
    "/usr/local/bin/python3"
    "/opt/homebrew/bin/python3"
    "python3"
    "python3.13" "python3.12" "python3.11" "python3.10" "python3.9"
)

PYTHON=""
for c in "${candidates[@]}"; do
    p="$(command -v "$c" 2>/dev/null || true)"
    [[ -n "$p" ]] || continue
    if python_ok "$p"; then PYTHON="$p"; break; fi
done

if [[ -z "$PYTHON" ]]; then
    echo "❌  No hay ningún Python 3.9+ con pyobjc/pynput funcionando."
    echo "    Prueba: /usr/local/bin/python3 -m pip install pyobjc pynput"
    echo "    O usa:  ./run.sh --python /ruta/a/python3"
    exit 1
fi

echo "▶️   Ejecutando con $PYTHON ($("$PYTHON" --version 2>&1))"
echo "    Log: ~/Documents/autoclicker_log.txt"
exec "$PYTHON" src/autoclicker.py
