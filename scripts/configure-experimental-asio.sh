#!/usr/bin/env bash
#
# Experimental Rocksmith Bottle configuration:
# PipeWire JACK -> WineASIO -> RS_ASIO -> Rocksmith.
#
# This is intended for a 32-bit Rocksmith executable in a Flatpak Bottles
# prefix. It modifies the selected bottle only after creating backups.

set -euo pipefail

BOTTLE_NAME="Rocksmith"
RUNNER_NAME="soda-9.0-1"
INSTALL_DEPS=0
INSTALL_RS_ASIO=0
APPLY=0
ASSUME_YES=0
RS_ASIO_VERSION="0.7.5"

usage() {
    cat <<'EOF'
Usage: configure-experimental-asio.sh [options]

Options:
  --bottle NAME        Bottles prefix to configure (default: Rocksmith)
  --runner NAME        Mutable Bottles runner to use (default: soda-9.0-1)
  --install-deps       Install host build dependencies with apt
  --install-rs-asio    Download and deploy the official RS_ASIO release
  --apply              Perform configuration changes (otherwise preflight only)
  --yes                Do not ask for confirmation with --apply
  -h, --help           Show this help

The RS_ASIO deployment is experimental. RS_ASIO officially supports the
Steam build of Rocksmith 2014; use it on another build only if you accept
that it may not work.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bottle) BOTTLE_NAME="$2"; shift 2 ;;
        --runner) RUNNER_NAME="$2"; shift 2 ;;
        --install-deps) INSTALL_DEPS=1; shift ;;
        --install-rs-asio) INSTALL_RS_ASIO=1; shift ;;
        --apply) APPLY=1; shift ;;
        --yes) ASSUME_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

info() { printf '[INFO] %s\n' "$*"; }
error() { printf '[ERROR] %s\n' "$*" >&2; }

APP_ID="com.usebottles.bottles"
DATA_ROOT="$HOME/.var/app/$APP_ID/data/bottles"
PREFIX="$DATA_ROOT/bottles/$BOTTLE_NAME"
RUNNER="$DATA_ROOT/runners/$RUNNER_NAME"
GAME_DIR="$PREFIX/drive_c/Program Files (x86)/Rocksmith 2014"
BACKUP_ROOT="${XDG_CONFIG_HOME:-$HOME/.config}/realtone-setup/backups/$BOTTLE_NAME"
BUILD_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/realtone-setup/wineasio"
RS_ASIO_URL="https://github.com/mdias/rs_asio/releases/download/v${RS_ASIO_VERSION}/release-${RS_ASIO_VERSION}.zip"

bottles() {
    flatpak run --command=bottles-cli "$APP_ID" "$@"
}

require_file() {
    [[ -f "$1" ]] || { error "Required file not found: $1"; exit 1; }
}

require_command() {
    command -v "$1" >/dev/null || { error "Required command not found: $1"; exit 1; }
}

ensure_dependencies() {
    local packages=(
        build-essential git pkg-config
        wine32-tools:i386 libwine-dev:i386 libjack-jackd2-dev:i386
    )

    if command -v winegcc >/dev/null && command -v winebuild >/dev/null \
        && [[ -f /usr/include/jack/jack.h ]] \
        && [[ -f /usr/include/wine/wine/windows/objbase.h ]]; then
        return
    fi
    if [[ $INSTALL_DEPS -ne 1 ]]; then
        error "WineASIO build dependencies are missing."
        error "Re-run with --install-deps to install: ${packages[*]}"
        exit 1
    fi

    info "Installing WineASIO build dependencies."
    sudo apt-get update
    sudo apt-get install -y "${packages[@]}"
}

preflight() {
    require_command flatpak
    require_command curl
    require_command unzip
    require_file "$PREFIX/user.reg"
    require_file "$GAME_DIR/Rocksmith2014.exe"
    require_file "$RUNNER/bin/wine"
    require_file "$RUNNER/lib32/wine/i386-unix/winepulse.so"
    [[ ! -e "$RUNNER/lib32/wine/i386-unix/wineasio32.dll.so" ]] || \
        info "WineASIO is already present in the selected runner."

    if pgrep -f '[R]ocksmith2014\.exe' >/dev/null; then
        error "Rocksmith is running. Exit the game before changing its runner or registry."
        exit 1
    fi

    if ! flatpak info --show-permissions "$APP_ID" | grep -q 'devices=all'; then
        error "Bottles does not have device access. Run:"
        error "flatpak override --user --device=all $APP_ID"
        exit 1
    fi
}

backup() {
    local timestamp
    timestamp="$(date +%s)"
    mkdir -p "$BACKUP_ROOT/$timestamp"
    cp "$PREFIX/bottle.yml" "$BACKUP_ROOT/$timestamp/bottle.yml"
    cp "$PREFIX/user.reg" "$BACKUP_ROOT/$timestamp/user.reg"
    cp "$GAME_DIR/Rocksmith.ini" "$BACKUP_ROOT/$timestamp/Rocksmith.ini"
    info "Backed up Bottle configuration to $BACKUP_ROOT/$timestamp"
}

build_wineasio() {
    rm -rf "$BUILD_ROOT/source"
    mkdir -p "$BUILD_ROOT"
    git clone --depth 1 --branch v1.3.0 https://github.com/wineasio/wineasio.git "$BUILD_ROOT/source"
    make -C "$BUILD_ROOT/source" 32 \
        INCLUDE_PATH="-I/usr/include/wine -I/usr/include/wine/wine/windows"

    require_file "$BUILD_ROOT/source/build32/wineasio32.dll"
    require_file "$BUILD_ROOT/source/build32/wineasio32.dll.so"
}

install_wineasio() {
    local source="$BUILD_ROOT/source/build32"
    cp "$source/wineasio32.dll.so" "$RUNNER/lib32/wine/i386-unix/"
    cp "$source/wineasio32.dll" "$RUNNER/lib32/wine/i386-windows/"
    mkdir -p "$PREFIX/drive_c/windows/syswow64"
    cp "$source/wineasio32.dll" "$PREFIX/drive_c/windows/syswow64/"

    bottles edit -b "$BOTTLE_NAME" --runner "$RUNNER_NAME"
    bottles edit -b "$BOTTLE_NAME" --env-var WINEASIO_AUTOSTART_SERVER=off
    bottles edit -b "$BOTTLE_NAME" --env-var WINEASIO_CONNECT_TO_HARDWARE=1
    bottles edit -b "$BOTTLE_NAME" --env-var WINEASIO_NUMBER_INPUTS=2
    bottles edit -b "$BOTTLE_NAME" --env-var WINEASIO_NUMBER_OUTPUTS=2
    timeout 60s flatpak run --command=bottles-cli "$APP_ID" shell -b "$BOTTLE_NAME" \
        -i 'regsvr32 C:\windows\syswow64\wineasio32.dll'
}

install_rs_asio() {
    local archive="$BUILD_ROOT/rs-asio-${RS_ASIO_VERSION}.zip"
    local unpacked="$BUILD_ROOT/rs-asio-${RS_ASIO_VERSION}"

    mkdir -p "$unpacked"
    curl -fL --retry 3 -o "$archive" "$RS_ASIO_URL"
    unzip -oq "$archive" -d "$unpacked"
    require_file "$unpacked/RS_ASIO.dll"
    require_file "$unpacked/avrt.dll"
    require_file "$unpacked/RS_ASIO.ini"

    cp "$unpacked/RS_ASIO.dll" "$unpacked/avrt.dll" "$GAME_DIR/"
    cat > "$GAME_DIR/RS_ASIO.ini" <<'EOF'
[Config]
EnableWasapiOutputs=0
EnableWasapiInputs=0
EnableAsio=1

[Asio]
BufferSizeMode=driver
CustomBufferSize=

[Asio.Output]
Driver=WineASIO
BaseChannel=0
EnableSoftwareEndpointVolumeControl=1
EnableSoftwareMasterVolumeControl=1
SoftwareMasterVolumePercent=100

[Asio.Input.0]
Driver=WineASIO
Channel=0
EnableSoftwareEndpointVolumeControl=1
EnableSoftwareMasterVolumeControl=1
SoftwareMasterVolumePercent=100
EOF
}

configure_pipewire_access() {
    flatpak override --user --filesystem=xdg-run/pipewire-0 "$APP_ID"
    pactl set-card-profile \
        alsa_card.usb-Hercules_Rocksmith_USB_Guitar_Adapter-00 \
        input:mono-fallback
    pactl set-default-source \
        alsa_input.usb-Hercules_Rocksmith_USB_Guitar_Adapter-00.mono-fallback
}

preflight
ensure_dependencies

if [[ $APPLY -ne 1 ]]; then
    info "Preflight passed. Re-run with --apply to create backups and configure WineASIO."
    exit 0
fi

if [[ $ASSUME_YES -ne 1 ]]; then
    read -r -p "Install the experimental WineASIO bridge into '$BOTTLE_NAME'? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || { info "Cancelled."; exit 0; }
fi

backup
configure_pipewire_access
build_wineasio
install_wineasio

if [[ $INSTALL_RS_ASIO -eq 1 ]]; then
    install_rs_asio
    info "RS_ASIO deployed. Launch Rocksmith and inspect RS_ASIO-log.txt."
else
    info "WineASIO installed. Re-run with --install-rs-asio to deploy the experimental RS_ASIO layer."
fi
