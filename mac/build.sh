#!/bin/bash
# Build ClipBridge.app and install it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -d .venv ]; then
    PY=$(command -v python3.13 || command -v python3.12 || command -v python3.11 || command -v python3.10 || command -v python3)
    "$PY" -m venv .venv
    .venv/bin/pip install --quiet --upgrade pip
    .venv/bin/pip install --quiet -r requirements.txt
fi

# Bundle icon from the shared asset, if iconutil is available
if [ -f ../assets/icon.png ] && command -v iconutil >/dev/null; then
    rm -rf ClipBridge.iconset
    mkdir ClipBridge.iconset
    for sz in 16 32 64 128 256 512; do
        sips -z $sz $sz ../assets/icon.png \
            --out "ClipBridge.iconset/icon_${sz}x${sz}.png" >/dev/null
    done
    iconutil -c icns ClipBridge.iconset -o ClipBridge.icns
    rm -rf ClipBridge.iconset
fi

rm -rf build dist
.venv/bin/python3 setup.py py2app

# Signed with the Apple Development certificate when there is one. An ad hoc
# signature changes on every build, and macOS drops the Accessibility grant
# along with it; a certificate signature stays the same, so the grant holds.
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
    codesign --force --deep --sign "$IDENTITY" dist/ClipBridge.app
    echo "Signed as $IDENTITY"
else
    echo "No Apple Development certificate, left ad hoc signed"
fi

echo
echo "Built dist/ClipBridge.app"

# Installing quits the running app, and a note being recorded at that moment
# is cut off where it stands. On 1 Dec 2026 that ended two minutes of dictation
# mid sentence. So the install waits for the recorder to be idle. A note that
# is only being transcribed is safe: it stays in pending and is picked up
# again at the next launch.
wait_for_recorder() {
    local partial="${CLIPBRIDGE_PENDING:-$HOME/.clipbridge/pending}/partial"
    local waited=0
    while find "$partial" -name '*.wav' 2>/dev/null | grep -q .; do
        if [ "$waited" -eq 0 ]; then
            echo "A note is being recorded. Waiting for it to finish before restarting ClipBridge."
        fi
        sleep 2
        waited=$((waited + 2))
        if [ "$waited" -ge 900 ]; then
            echo "Still recording after 15 minutes. Not installed. Run ./build.sh --install again."
            return 1
        fi
    done
}

# A note still being transcribed survives the restart in pending, but the new
# instance picks it up silently a little later. So the install also waits for
# notes saved in the last 20 minutes to leave pending, up to 5 minutes; an
# older one is a note that failed and is waiting on the network.
wait_for_transcribing() {
    local pending="${CLIPBRIDGE_PENDING:-$HOME/.clipbridge/pending}"
    local waited=0
    while find "$pending" -maxdepth 1 -name '*.wav' -mmin -20 2>/dev/null | grep -q .; do
        if [ "$waited" -eq 0 ]; then
            echo "A note is being transcribed. Waiting for it before restarting ClipBridge."
        fi
        sleep 2
        waited=$((waited + 2))
        if [ "$waited" -ge 300 ]; then
            echo "Still transcribing after 5 minutes. Restarting anyway; the note stays in pending."
            return 0
        fi
    done
}

if [ "${1:-}" = "--install" ]; then
    wait_for_recorder
    wait_for_transcribing
    osascript -e 'quit app "ClipBridge"' 2>/dev/null || true
    sleep 1
    # a polite quit can be ignored; make sure the old instance is really
    # gone, or open -a will reactivate it instead of launching the new one
    if pgrep -f "ClipBridge.app" >/dev/null; then
        pkill -f "ClipBridge.app" || true
        sleep 1
    fi
    rm -rf "/Applications/ClipBridge.app"
    cp -R "dist/ClipBridge.app" /Applications/
    # by full path, never by name. LaunchServices has both this build
    # directory and /Applications registered under the same name, and it
    # picked dist last time, so a stale dist could be launched while the
    # installed copy sat there unused and the two looked identical
    open "/Applications/ClipBridge.app"
    echo "Installed to /Applications and launched."
fi
