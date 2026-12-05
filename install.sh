#!/bin/bash
# ClipBridge voice notes on a Mac, from nothing, with one line in Terminal:
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/mustafaalbaree-uky/ClipBridge/main/install.sh)"
#
# Press a hotkey, speak, press it again, and the transcript is on the
# clipboard. This installs everything that takes: Homebrew when the Mac has
# none (the one step that asks for the Mac's login password), whisper.cpp,
# Python, the speech model (1.6 GB) and ClipBridge.app itself, built on this
# Mac and put in /Applications. No sync config is written, so the app runs as
# voice notes only.
#
# Every step looks at what is already there first. The same line run again
# carries on from wherever a failed run stopped, and later on it is the
# update: it pulls the newest ClipBridge and rebuilds.
#
# CLIPBRIDGE_BUILD_ONLY=1 stops after the build and leaves /Applications and
# a running ClipBridge alone.
#
# Written for the bash 3.2 that ships with macOS.

set -euo pipefail

REPO_URL='https://github.com/mustafaalbaree-uky/ClipBridge.git'
BREW_INSTALLER='https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh'
MODEL_URL='https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin'
# Size and SHA-256 of ggml-large-v3-turbo.bin as Hugging Face lists it. A
# download that stops early leaves a file whisper.cpp cannot load, and the
# app would only say so at the first note.
MODEL_BYTES=1624555275
MODEL_SHA256='1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69'

DATA="$HOME/.clipbridge"
MODEL="$DATA/models/ggml-large-v3-turbo.bin"
LOG="$DATA/install.log"
APP_LOG="$DATA/mac_debug.log"
RERUN='Paste the same line into Terminal again and it carries on from here.'

BREW=''
SRC=''
KEEPALIVE_PID=''
USED_SUDO=''

step() { printf '\n\033[1m%s\033[0m\n' "$*"; }
say()  { printf '%s\n' "$*"; }
die()  { printf '\n\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

file_bytes() { stat -f %z "$1" 2>/dev/null || echo 0; }

cleanup() {
    if [ -n "$KEEPALIVE_PID" ]; then kill "$KEEPALIVE_PID" 2>/dev/null || true; fi
    if [ -n "$USED_SUDO" ]; then /usr/bin/sudo -k 2>/dev/null || true; fi
}

find_brew() {
    local b
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -x "$b" ]; then BREW="$b"; return 0; fi
    done
    BREW=$(command -v brew || true)
}

# Runs a long, chatty command with its output in the install log and a dot
# every few seconds on screen, so a failure is not buried under a build's
# worth of scrolling and a quiet stretch does not look like a hang.
quietly() {
    local pid status=0
    "$@" >>"$LOG" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        printf '.'
        sleep 3
    done
    wait "$pid" || status=$?
    printf '\n'
    return "$status"
}

check_mac() {
    step '1 of 6  This Mac'
    [ "$(uname -s)" = Darwin ] || die 'This installs the Mac app. It needs macOS.'
    [ "$(id -u)" -ne 0 ] || die 'Run this as the person who will use ClipBridge, without sudo.'
    local arch free need
    arch=$(uname -m)
    free=$(df -g "$HOME" | awk 'NR==2 {print $4}')
    say "macOS $(sw_vers -productVersion), $arch, $free GB free."
    if [ "$arch" != arm64 ]; then
        say 'This is an Intel Mac. Transcription runs several times slower here than on Apple Silicon.'
    fi
    # The model, the Python environment and the app come to about 3 GB.
    # Homebrew brings Apple's Command Line Tools with it, which is most of
    # the difference.
    need=4
    if [ -z "$BREW" ]; then need=10; fi
    [ "$free" -ge "$need" ] || die "ClipBridge needs $need GB free here and this Mac has $free GB."
}

install_homebrew() {
    step '2 of 6  Homebrew'
    if [ -n "$BREW" ]; then
        say "Already here, at $BREW."
        PATH="$(dirname "$BREW"):$PATH"
        return 0
    fi
    say "Homebrew is not on this Mac. Installing it takes this Mac's login password."
    say 'Type the password and press Return. Nothing shows on screen as it is typed.'
    /usr/bin/sudo -v || die 'That password was not accepted, or this account may not install software. Use an administrator account.'
    USED_SUDO=1
    # Homebrew's installer downloads Apple's Command Line Tools, which can
    # outlast the five minutes a password is remembered for. This keeps it
    # remembered until the installer is done, so the password is typed once.
    ( while kill -0 "$$" 2>/dev/null; do
          /usr/bin/sudo -n -v 2>/dev/null || exit 0
          sleep 50
      done ) &
    KEEPALIVE_PID=$!
    local installer
    installer=$(curl -fsSL "$BREW_INSTALLER") \
        || die "Homebrew's installer did not download. Check the internet connection. $RERUN"
    say 'Installing Homebrew. This can take ten minutes or more.'
    NONINTERACTIVE=1 /bin/bash -c "$installer" \
        || die "Homebrew did not finish installing. $RERUN"
    kill "$KEEPALIVE_PID" 2>/dev/null || true
    KEEPALIVE_PID=''
    /usr/bin/sudo -k 2>/dev/null || true
    USED_SUDO=''
    find_brew
    [ -n "$BREW" ] || die "Homebrew installed but brew is not where it should be. $RERUN"
    PATH="$(dirname "$BREW"):$PATH"
    # So brew is found in every Terminal window opened after this one.
    if ! grep -qsF "$BREW shellenv" "$HOME/.zprofile"; then
        printf '\neval "$(%s shellenv)"\n' "$BREW" >> "$HOME/.zprofile"
    fi
}

install_tools() {
    step '3 of 6  whisper.cpp and Python'
    export HOMEBREW_NO_ENV_HINTS=1
    local formula
    for formula in whisper-cpp python@3.13; do
        if "$BREW" list --formula "$formula" >/dev/null 2>&1; then
            say "$formula is already here."
        else
            "$BREW" install "$formula" || die "$formula did not install. $RERUN"
        fi
    done
    command -v whisper-cli >/dev/null || command -v whisper-cpp >/dev/null \
        || die "whisper.cpp installed but its command is missing. $RERUN"
    command -v python3.13 >/dev/null || die "Python installed but python3.13 is missing. $RERUN"
    if ! xcode-select -p >/dev/null 2>&1; then
        xcode-select --install 2>/dev/null || true
        die "Apple's Command Line Tools are missing. A window has opened to install them. When it finishes, paste the same line into Terminal again."
    fi
}

fetch_source() {
    step '4 of 6  ClipBridge'
    # A copy cloned by hand to ~/ClipBridge is kept and updated in place.
    SRC="$DATA/src"
    if [ -d "$HOME/ClipBridge/.git" ]; then SRC="$HOME/ClipBridge"; fi
    if [ -d "$SRC/.git" ]; then
        git -C "$SRC" pull --ff-only \
            || die "The copy in $SRC did not update. Files in it may have been edited by hand."
    else
        rm -rf "$SRC.new"
        git clone "$REPO_URL" "$SRC.new" || die "ClipBridge did not download. $RERUN"
        mv "$SRC.new" "$SRC"
    fi
    say "In $SRC, at $(git -C "$SRC" log -1 --format='%h from %cd' --date=format:'%-d %b %Y')."
}

fetch_model() {
    step '5 of 6  Speech model (1.6 GB)'
    local part="$MODEL.part" try
    if [ "$(file_bytes "$MODEL")" = "$MODEL_BYTES" ]; then
        say 'Already here.'
        return 0
    fi
    mkdir -p "$DATA/models"
    for try in 1 2 3 4 5; do
        if [ "$(file_bytes "$part")" = "$MODEL_BYTES" ]; then break; fi
        if [ "$(file_bytes "$part")" -gt "$MODEL_BYTES" ]; then rm -f "$part"; fi
        if [ "$try" -gt 1 ]; then say 'The download stopped. Picking it up where it left off.'; sleep 3; fi
        curl -L --fail --progress-bar -C - -o "$part" "$MODEL_URL" || true
    done
    [ "$(file_bytes "$part")" = "$MODEL_BYTES" ] \
        || die "The speech model did not finish downloading. $RERUN"
    say 'Checking the download.'
    if [ "$(shasum -a 256 "$part" | awk '{print $1}')" != "$MODEL_SHA256" ]; then
        rm -f "$part"
        die "The speech model arrived damaged and was deleted. $RERUN"
    fi
    mv "$part" "$MODEL"
}

build_app() {
    step '6 of 6  Building ClipBridge'
    cd "$SRC/mac"
    if [ -d .venv ]; then
        if .venv/bin/python3 -c 'import sys' >/dev/null 2>&1; then
            # an update can bring a new package with it
            quietly .venv/bin/python3 -m pip install --quiet -r requirements.txt \
                || die "The Python packages did not update. The last lines of $LOG say why."
        else
            # made by a Python that has since been removed
            rm -rf .venv
        fi
    fi
    say 'A few minutes.'
    : > "$DATA/.install-started"
    local mode='--install'
    if [ -n "${CLIPBRIDGE_BUILD_ONLY:-}" ]; then mode=''; fi
    if ! quietly ./build.sh $mode; then
        tail -n 25 "$LOG" >&2
        die "The build failed. Everything it printed is in $LOG."
    fi
}

confirm_running() {
    # The app rewrites its log at every launch, as JSON with one key to a
    # line, and opens it with what it found: whether it can record, and
    # under local_asr what transcription is missing when it cannot.
    local i line=''
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if [ "$APP_LOG" -nt "$DATA/.install-started" ]; then
            line=$(grep -m 1 '"can_record"' "$APP_LOG" 2>/dev/null || true)
            if [ -n "$line" ]; then break; fi
        fi
        sleep 1
    done
    rm -f "$DATA/.install-started"
    if [ -z "$line" ]; then
        die "ClipBridge is in /Applications but did not report starting. Open it from Applications; $APP_LOG says what it found."
    fi
    case "$line" in
        *'"can_record": true'*) ;;
        *) grep '"local_asr"' "$APP_LOG" || true
           die 'ClipBridge started but cannot record. The line above says what is missing.' ;;
    esac
}

main() {
    trap cleanup EXIT
    mkdir -p "$DATA"
    printf '\n%s\n' "ClipBridge install, $(date '+%-d %b %Y %H:%M')" >> "$LOG"

    find_brew
    check_mac
    install_homebrew
    install_tools
    fetch_source
    fetch_model
    build_app

    if [ -n "${CLIPBRIDGE_BUILD_ONLY:-}" ]; then
        rm -f "$DATA/.install-started"
        step 'Built, not installed'
        say "$SRC/mac/dist/ClipBridge.app"
        return 0
    fi

    confirm_running

    step 'ClipBridge is installed and running'
    cat <<'EOF'
Its clipboard icon is in the menu bar. It opens by itself at login.

  1. Press Control + Option + Space.
     The first time, macOS asks to use the microphone. Click Allow.
  2. Speak.
  3. Press Control + Option + Space again.
     The text is on the clipboard a few seconds later.
  4. Press Command + V wherever it should go.

To update ClipBridge later, paste the same line into Terminal again.
EOF
}

main "$@"
