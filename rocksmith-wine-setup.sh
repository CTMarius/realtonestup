#!/usr/bin/env bash
###############################################################################
# rocksmith-wine-setup.sh
# One-stop script to configure Rocksmith's RealTone Cable in Wine/Bottles
# on Lubuntu with PulseAudio.
#
# What it does:
#   1. Detects the RealTone Cable USB device
#   2. Configures PulseAudio for low-latency + RealTone Cable source
#   3. Sets up ALSA passthrough for the cable
#   4. Configures Wine registry in the Bottles prefix for audio
#   5. Patches Rocksmith.ini inside the bottle
#   6. Sets udev rules so the cable is accessible without root
#
# Usage:  chmod +x rocksmith-wine-setup.sh && ./rocksmith-wine-setup.sh
###############################################################################

set -euo pipefail

# ─── Colours ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── 0. Pre-flight checks ────────────────────────────────────────────────────
if [[ $EUID -eq 0 ]]; then
    error "Do NOT run this script as root. Run as your normal user."
    exit 1
fi

info "Installing required packages (will ask for sudo password once)..."
sudo apt-get update -qq
sudo apt-get install -y -qq \
    pulseaudio pavucontrol alsa-utils libasound2-plugins \
    winbind > /dev/null 2>&1 || true

# ─── 1. Detect Bottles prefix path ───────────────────────────────────────────
info "Searching for Bottles prefix..."

# Bottles can be installed via Flatpak or natively
FLATPAK_PATH="$HOME/.var/app/com.usebottles.bottles/data/bottles/bottles"
NATIVE_PATH="$HOME/.local/share/bottles/bottles"

BOTTLES_ROOT=""
if [[ -d "$FLATPAK_PATH" ]]; then
    BOTTLES_ROOT="$FLATPAK_PATH"
    info "Found Flatpak Bottles at: $BOTTLES_ROOT"
elif [[ -d "$NATIVE_PATH" ]]; then
    BOTTLES_ROOT="$NATIVE_PATH"
    info "Found native Bottles at: $BOTTLES_ROOT"
else
    error "Cannot find Bottles data directory."
    error "Looked in:"
    error "  $FLATPAK_PATH"
    error "  $NATIVE_PATH"
    read -rp "Enter full path to your Bottles bottles directory: " BOTTLES_ROOT
    if [[ ! -d "$BOTTLES_ROOT" ]]; then
        error "Directory does not exist: $BOTTLES_ROOT"
        exit 1
    fi
fi

# List available bottles and let user pick
mapfile -t BOTTLES < <(find "$BOTTLES_ROOT" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null | sort)
if [[ ${#BOTTLES[@]} -eq 0 ]]; then
    error "No bottles found in $BOTTLES_ROOT"
    exit 1
fi

if [[ ${#BOTTLES[@]} -eq 1 ]]; then
    BOTTLE_NAME="${BOTTLES[0]}"
    info "Only one bottle found: $BOTTLE_NAME"
else
    echo ""
    info "Available bottles:"
    for i in "${!BOTTLES[@]}"; do
        echo "  $((i+1)). ${BOTTLES[$i]}"
    done
    read -rp "Select bottle number [1-${#BOTTLES[@]}]: " PICK
    BOTTLE_NAME="${BOTTLES[$((PICK-1))]}"
fi

WINEPREFIX="$BOTTLES_ROOT/$BOTTLE_NAME"
info "Using Wine prefix: $WINEPREFIX"

# ─── 2. Detect RealTone Cable ────────────────────────────────────────────────
info "Looking for RealTone Cable..."

# Ubisoft/Hercules RealTone Cable USB ID
RT_VID="12ba"
RT_PID="00ff"

if lsusb 2>/dev/null | grep -qi "12ba:00ff\|Rocksmith\|Real.*Tone"; then
    info "RealTone Cable detected via USB!"
else
    warn "RealTone Cable NOT detected via lsusb."
    warn "Make sure the cable is plugged in. Continuing anyway..."
fi

# Find the ALSA card number for the cable
RT_CARD=""
RT_DEVICE=""
for card_dir in /proc/asound/card*/; do
    card_num=$(basename "$card_dir" | sed 's/card//')
    if grep -qiE "Rocksmith|USB-Audio.*Hercules|12ba" "$card_dir/id" "$card_dir/usbid" "$card_dir/codec#0" 2>/dev/null; then
        RT_CARD="$card_num"
        break
    fi
done

# Fallback: look through arecord output
if [[ -z "$RT_CARD" ]]; then
    RT_CARD=$(arecord -l 2>/dev/null | grep -iE "Rocksmith|Hercules|USB Audio" | head -1 | sed -n 's/^card \([0-9]*\):.*/\1/p') || true
fi

if [[ -z "$RT_CARD" ]]; then
    warn "Could not auto-detect RealTone Cable ALSA card number."
    echo ""
    arecord -l 2>/dev/null || true
    echo ""
    read -rp "Enter the card number for the RealTone Cable (e.g., 1): " RT_CARD
fi

RT_DEVICE="0"  # subdevice 0 is standard
info "RealTone Cable ALSA: hw:${RT_CARD},${RT_DEVICE}"

# ─── 3. Udev rule for RealTone Cable ─────────────────────────────────────────
info "Setting up udev rule for RealTone Cable..."

UDEV_RULE="/etc/udev/rules.d/70-rocksmith-realtone.rules"
RULE_CONTENT="# Ubisoft Rocksmith RealTone Cable - allow user access
SUBSYSTEM==\"usb\", ATTR{idVendor}==\"${RT_VID}\", ATTR{idProduct}==\"${RT_PID}\", MODE=\"0666\", TAG+=\"uaccess\"
# Also tag the sound device
SUBSYSTEM==\"sound\", ATTRS{idVendor}==\"${RT_VID}\", ATTRS{idProduct}==\"${RT_PID}\", MODE=\"0666\", TAG+=\"uaccess\""

if [[ ! -f "$UDEV_RULE" ]] || ! diff -q <(echo "$RULE_CONTENT") "$UDEV_RULE" &>/dev/null; then
    echo "$RULE_CONTENT" | sudo tee "$UDEV_RULE" > /dev/null
    sudo udevadm control --reload-rules
    sudo udevadm trigger
    info "Udev rules installed and reloaded."
else
    info "Udev rules already in place."
fi

# ─── 4. ALSA configuration ───────────────────────────────────────────────────
info "Configuring ALSA for RealTone Cable passthrough..."

ASOUNDRC="$HOME/.asoundrc"

# Backup existing config
if [[ -f "$ASOUNDRC" ]]; then
    cp "$ASOUNDRC" "${ASOUNDRC}.bak.$(date +%s)"
    info "Backed up existing .asoundrc"
fi

cat > "$ASOUNDRC" << EOF
# ─── RealTone Cable direct capture device ────────────────────────────────────
# This gives Wine/ALSA a named device "realtone" pointing at the cable.

pcm.realtone {
    type hw
    card ${RT_CARD}
    device ${RT_DEVICE}
    format S16_LE
    rate 48000
}

ctl.realtone {
    type hw
    card ${RT_CARD}
}

# Default remains PulseAudio for everything else
pcm.!default {
    type pulse
}

ctl.!default {
    type pulse
}

# Plug wrapper for apps that need format conversion
pcm.realtone_plug {
    type plug
    slave.pcm "realtone"
}
EOF

info "ALSA config written to $ASOUNDRC"

# ─── 5. PulseAudio configuration ─────────────────────────────────────────────
info "Configuring PulseAudio for low-latency + RealTone Cable..."

PA_DEFAULT="$HOME/.config/pulse/default.pa"
PA_DAEMON="$HOME/.config/pulse/daemon.conf"

mkdir -p "$HOME/.config/pulse"

# Backup existing configs
for f in "$PA_DEFAULT" "$PA_DAEMON"; do
    [[ -f "$f" ]] && cp "$f" "${f}.bak.$(date +%s)"
done

# ── daemon.conf: low-latency settings ──
cat > "$PA_DAEMON" << 'EOF'
# PulseAudio daemon config for Rocksmith / low-latency audio
default-sample-format = s16le
default-sample-rate = 48000
alternate-sample-rate = 44100
default-sample-channels = 2
default-fragments = 2
default-fragment-size-msec = 5
resample-method = speex-float-1
high-priority = yes
nice-level = -11
realtime-scheduling = yes
realtime-priority = 9
flat-volumes = no
EOF

info "PulseAudio daemon.conf written (low-latency)."

# ── default.pa: load system defaults + RealTone source exclusively ──
cat > "$PA_DEFAULT" << EOF
#!/usr/bin/pulseaudio -nF
# Load the system-wide defaults first
.include /etc/pulse/default.pa

# ─── RealTone Cable: load as an ALSA source ──────────────────────────────────
# This exposes the cable as a PulseAudio source that Wine can see.
load-module module-alsa-source device=hw:${RT_CARD},${RT_DEVICE} source_name=RealTone_Cable source_properties=device.description="Rocksmith_RealTone_Cable" rate=48000 format=s16le channels=1 fragment_size=256 fragments=2 tsched=0

# Ensure Wine can use native ALSA alongside Pulse
load-module module-native-protocol-unix auth-anonymous=1
EOF

info "PulseAudio default.pa written with RealTone Cable source."

# Restart PulseAudio to pick up changes
info "Restarting PulseAudio..."
pulseaudio --kill 2>/dev/null || true
sleep 1
pulseaudio --start 2>/dev/null || true
sleep 1

# Verify the source loaded
if pactl list sources short 2>/dev/null | grep -qi "RealTone"; then
    info "RealTone Cable source is active in PulseAudio."
else
    warn "RealTone Cable source not showing in PulseAudio."
    warn "This may be because the cable is not plugged in, or the card number is wrong."
    warn "Run 'pactl list sources short' to debug after plugging in the cable."
fi

# ─── 6. Wine registry configuration inside the bottle ────────────────────────
info "Configuring Wine audio registry in the bottle..."

WINE_USER_REG="$WINEPREFIX/user.reg"
WINE_SYSTEM_REG="$WINEPREFIX/system.reg"

# Determine the Wine binary Bottles uses
WINE_BIN=""
# Check common Bottles runner locations
for runner_base in \
    "$HOME/.var/app/com.usebottles.bottles/data/bottles/runners" \
    "$HOME/.local/share/bottles/runners"; do
    if [[ -d "$runner_base" ]]; then
        # Find newest runner
        RUNNER_DIR=$(find "$runner_base" -maxdepth 1 -mindepth 1 -type d | sort -V | tail -1)
        if [[ -n "$RUNNER_DIR" && -x "$RUNNER_DIR/bin/wine" ]]; then
            WINE_BIN="$RUNNER_DIR/bin/wine"
            break
        elif [[ -n "$RUNNER_DIR" && -x "$RUNNER_DIR/bin/wine64" ]]; then
            WINE_BIN="$RUNNER_DIR/bin/wine64"
            break
        fi
    fi
done

# Fallback to system wine
if [[ -z "$WINE_BIN" ]]; then
    WINE_BIN=$(which wine 2>/dev/null || true)
fi

if [[ -z "$WINE_BIN" ]]; then
    warn "Could not find Wine binary. Will patch registry files directly."
fi

# ── Direct registry patching (works regardless of wine binary) ──
# We need to set:
#  HKCU\Software\Wine\Drivers     -> Audio = alsa    (use ALSA to bypass pulse issues)
#  HKCU\Software\Wine\DirectSound -> various low-latency settings

REG_PATCH_FILE=$(mktemp /tmp/rocksmith_wine_XXXXXX.reg)

cat > "$REG_PATCH_FILE" << 'REGEOF'
REGEDIT4

[HKEY_CURRENT_USER\Software\Wine\Drivers]
"Audio"="alsa"

[HKEY_CURRENT_USER\Software\Wine\DirectSound]
"DefaultPlayDevice"=""
"DefaultCaptureDevice"=""
"MaxShadowSize"="0"
"EmulDriver"="N"
"HardwareAcceleration"="Full"
"DefaultBitsPerSample"="16"
"DefaultSampleRate"="48000"

[HKEY_CURRENT_USER\Software\Wine\DirectSound\Devices]

REGEOF

# Apply via regedit if wine binary available, otherwise patch manually
if [[ -n "$WINE_BIN" && -x "$WINE_BIN" ]]; then
    info "Applying registry via Wine regedit..."
    WINEPREFIX="$WINEPREFIX" "$WINE_BIN" regedit "$REG_PATCH_FILE" 2>/dev/null || {
        warn "regedit failed, will patch user.reg directly."
        WINE_BIN=""
    }
fi

# Always do manual patching to be safe
if [[ -f "$WINE_USER_REG" ]]; then
    info "Patching user.reg directly..."
    cp "$WINE_USER_REG" "${WINE_USER_REG}.bak.$(date +%s)"

    # Remove existing Wine\Drivers section if present, then re-add
    PATCHED=0

    if grep -q '\[Software\\\\Wine\\\\Drivers\]' "$WINE_USER_REG" 2>/dev/null; then
        # Update existing Audio driver entry
        sed -i 's/^"Audio"="[^"]*"/"Audio"="alsa"/' "$WINE_USER_REG"
        PATCHED=1
    fi

    if [[ $PATCHED -eq 0 ]]; then
        # Append the Wine audio configuration
        cat >> "$WINE_USER_REG" << 'APPENDEOF'

[Software\\Wine\\Drivers] 1617181920
#time=1d00000000000
"Audio"="alsa"

[Software\\Wine\\DirectSound] 1617181920
#time=1d00000000000
"MaxShadowSize"="0"
"EmulDriver"="N"
"HardwareAcceleration"="Full"
"DefaultBitsPerSample"="16"
"DefaultSampleRate"="48000"

APPENDEOF
        info "Appended Wine audio config to user.reg"
    else
        info "Updated existing Wine audio driver config in user.reg"
    fi
else
    warn "user.reg not found at $WINE_USER_REG - the bottle may not be initialized."
fi

rm -f "$REG_PATCH_FILE"

# ─── 7. ALSA override for Wine inside the bottle ─────────────────────────────
# Wine (when using ALSA driver) needs to know which device to capture from.
# We create an .asoundrc inside the Wine prefix that maps "default" capture
# to the RealTone Cable.

WINE_ASOUNDRC="$WINEPREFIX/.asoundrc"
cat > "$WINE_ASOUNDRC" << EOF
# Wine-prefix-local ALSA config: RealTone Cable as default capture
pcm.!default {
    type asym
    playback.pcm {
        type plug
        slave.pcm "pulse"
    }
    capture.pcm {
        type plug
        slave.pcm "realtone_hw"
    }
}

pcm.realtone_hw {
    type hw
    card ${RT_CARD}
    device ${RT_DEVICE}
    format S16_LE
    rate 48000
}

ctl.!default {
    type hw
    card ${RT_CARD}
}
EOF

info "Wine-prefix ALSA config written (capture → RealTone Cable)."

# ─── 8. wineasio / Rocksmith.ini ──────────────────────────────────────────────
info "Looking for Rocksmith.ini to patch..."

# Search for Rocksmith.ini in the bottle
RS_INI=""
while IFS= read -r -d '' f; do
    RS_INI="$f"
    break
done < <(find "$WINEPREFIX" -iname "Rocksmith.ini" -print0 2>/dev/null)

if [[ -n "$RS_INI" ]]; then
    info "Found Rocksmith.ini at: $RS_INI"
    cp "$RS_INI" "${RS_INI}.bak.$(date +%s)"

    # Ensure the critical audio settings are correct
    # ExclusiveMode=1 is required for the cable
    # LatencyBuffer and ForceDefaultPlaybackDevice settings

    update_ini_value() {
        local file="$1" key="$2" value="$3"
        if grep -qi "^${key}=" "$file" 2>/dev/null; then
            sed -i "s/^${key}=.*/${key}=${value}/i" "$file"
        else
            echo "${key}=${value}" >> "$file"
        fi
    }

    update_ini_value "$RS_INI" "ExclusiveMode" "1"
    update_ini_value "$RS_INI" "LatencyBuffer" "4"
    update_ini_value "$RS_INI" "ForceDefaultPlaybackDevice" "0"
    update_ini_value "$RS_INI" "ForceWDM" "0"
    update_ini_value "$RS_INI" "ForceDirectXSink" "0"
    update_ini_value "$RS_INI" "DumpAudioLog" "1"
    update_ini_value "$RS_INI" "MaxOutputBufferSize" "0"
    update_ini_value "$RS_INI" "RealToneCableOnly" "0"
    update_ini_value "$RS_INI" "Win32UltraLowLatencyMode" "1"

    info "Rocksmith.ini patched for low-latency + cable detection."
else
    warn "Rocksmith.ini not found. It will be created when the game first runs."
    warn "After first run, re-run this script or manually set ExclusiveMode=1 in Rocksmith.ini"
fi

# ─── 9. Environment variables launch script ──────────────────────────────────
LAUNCH_SCRIPT="$HOME/launch-rocksmith.sh"

cat > "$LAUNCH_SCRIPT" << EOF
#!/usr/bin/env bash
###############################################################################
# Launch Rocksmith with proper audio environment
# Run this instead of launching directly from Bottles for best results.
###############################################################################

export WINEPREFIX="$WINEPREFIX"
export WINEDEBUG="-all"

# Force Wine to use ALSA (bypass PulseAudio for the game)
export WINEALSA_CAPTURE_DEVICE="hw:${RT_CARD},${RT_DEVICE}"
export WINEALSA_PLAYBACK_DEVICE="default"

# PulseAudio: suspend the RealTone source so ALSA can grab it exclusively
echo "Suspending PulseAudio RealTone source for exclusive ALSA access..."
RT_SOURCE=\$(pactl list sources short 2>/dev/null | grep -i "RealTone\|alsa_input.*${RT_CARD}" | awk '{print \$1}')
if [[ -n "\$RT_SOURCE" ]]; then
    pactl suspend-source "\$RT_SOURCE" 1 2>/dev/null || true
    echo "Suspended PulseAudio source #\$RT_SOURCE"
fi

# Also tell PulseAudio to release the device
# (pasuspender releases ALSA devices held by PA for the duration of the command)
echo "Launching Rocksmith..."

# Find Rocksmith exe
RS_EXE=""
for candidate in \\
    "\$WINEPREFIX/drive_c/Program Files (x86)/Steam/steamapps/common/Rocksmith2014/Rocksmith2014.exe" \\
    "\$WINEPREFIX/drive_c/Program Files/Steam/steamapps/common/Rocksmith2014/Rocksmith2014.exe" \\
    "\$WINEPREFIX/drive_c/Games/Rocksmith2014/Rocksmith2014.exe"; do
    if [[ -f "\$candidate" ]]; then
        RS_EXE="\$candidate"
        break
    fi
done

# Fallback: search
if [[ -z "\$RS_EXE" ]]; then
    RS_EXE=\$(find "\$WINEPREFIX" -iname "Rocksmith2014.exe" -print -quit 2>/dev/null)
fi

if [[ -z "\$RS_EXE" ]]; then
    echo "ERROR: Cannot find Rocksmith2014.exe in the bottle."
    echo "Please edit this script and set RS_EXE manually."
    exit 1
fi

RS_DIR=\$(dirname "\$RS_EXE")

# Use pasuspender to release ALSA devices from PulseAudio during game run
cd "\$RS_DIR"
pasuspender -- ${WINE_BIN:-wine} "\$RS_EXE" "\$@"

# Re-enable PulseAudio source after game exits
if [[ -n "\$RT_SOURCE" ]]; then
    pactl suspend-source "\$RT_SOURCE" 0 2>/dev/null || true
fi

echo "Rocksmith exited. PulseAudio re-enabled."
EOF

chmod +x "$LAUNCH_SCRIPT"
info "Launch script created at: $LAUNCH_SCRIPT"

# ─── 10. Summary ─────────────────────────────────────────────────────────────
echo ""
echo "============================================================================="
echo -e "${GREEN}  Rocksmith Wine/Bottles Audio Setup Complete!${NC}"
echo "============================================================================="
echo ""
echo "  What was configured:"
echo "    1. Udev rules       → /etc/udev/rules.d/70-rocksmith-realtone.rules"
echo "    2. ALSA config       → ~/.asoundrc  (RealTone as named device)"
echo "    3. PulseAudio daemon → ~/.config/pulse/daemon.conf  (low latency)"
echo "    4. PulseAudio source → ~/.config/pulse/default.pa   (RealTone source)"
echo "    5. Wine registry     → Audio driver set to ALSA in bottle"
echo "    6. Wine ALSA config  → Bottle prefix .asoundrc (capture → cable)"
if [[ -n "$RS_INI" ]]; then
echo "    7. Rocksmith.ini     → ExclusiveMode=1, low-latency settings"
fi
echo "    8. Launch script     → ~/launch-rocksmith.sh"
echo ""
echo "  HOW TO LAUNCH:"
echo "    Option A: Run ~/launch-rocksmith.sh  (recommended)"
echo "    Option B: In Bottles, add these environment variables:"
echo "              WINEALSA_CAPTURE_DEVICE=hw:${RT_CARD},${RT_DEVICE}"
echo "              Then use pasuspender before launching."
echo ""
echo "  TROUBLESHOOTING:"
echo "    - No cable detected?  → Unplug/replug cable, run 'arecord -l'"
echo "    - No sound at all?    → Run 'pavucontrol', check Recording tab"
echo "    - Crackling/latency?  → Try LatencyBuffer=2 in Rocksmith.ini"
echo "    - Still issues?       → Run 'WINEDEBUG=+dsound wine ...' for debug"
echo ""
echo "  NOTE: If using Flatpak Bottles, you may also need to grant"
echo "        device access:  flatpak override --user --device=all com.usebottles.bottles"
echo ""
echo "============================================================================="
