# Project Handoff

## Purpose

This project is replacing a destructive PulseAudio-era setup script with a
Rust/GTK configuration assistant for Rocksmith 2014, a RealTone cable, Wine,
and Bottles on Linux. The intended outcome is an auditable, reversible setup
that can overcome Rocksmith's Wine device-recognition gap.

## Repository state

- `src/main.rs` is a Rust GTK diagnostic/setup assistant.
- `scripts/configure-experimental-asio.sh` is the active experimental
  configuration script.
- `legacy/rocksmith-wine-setup.sh` is retained only as historical context.
  Do not run it: it rewrites global ALSA/PulseAudio configuration and targets
  a legacy PulseAudio stack.
- Build the UI with `cargo build --release --features gui`.
- Run tests with `cargo test --all-features`.

## Verified host state

- Ubuntu 24.04 with PipeWire 1.0.5 and WirePlumber, not a PulseAudio daemon.
- The RealTone cable is present as USB `12ba:00ff`, ALSA
  `hw:CARD=Adapter,DEV=0`.
- A five-second direct capture test measured a valid guitar signal
  (`peak -4.7 dBFS`).
- Flatpak Bottles has device access enabled.
- The Rocksmith Bottle is:
  `~/.var/app/com.usebottles.bottles/data/bottles/bottles/Rocksmith`.
- Rocksmith is 32-bit and its executable is under
  `drive_c/Program Files (x86)/Rocksmith 2014/Rocksmith2014.exe`.
- The Bottle originally forced a non-working NVIDIA path. It now uses
  `discrete_gpu: false`, which launches DXVK on Intel Mesa Vulkan.
- Stereo playback is confirmed through the EPOS ADAPT 660 A2DP PipeWire sink.

## Direct ALSA result

The direct Wine ALSA route is fully diagnosed but does not solve the final
Rocksmith recognition problem:

1. Linux detects and captures the cable.
2. Wine lists the adapter as a capture device.
3. Rocksmith never opens the cable capture PCM and still reports the cable
   as unplugged.

The current Bottle uses the hybrid playback configuration:

- Wine driver: `alsa`
- Wine input: `hw:CARD=Adapter,DEV=0`
- Wine output: `pulse` through the Flatpak PipeWire compatibility socket

Keep PipeWire's RealTone card profile `off` for this direct Wine ALSA route
so Wine can open the cable exclusively. The experimental ASIO route instead
requires PipeWire to expose the RealTone source.

## Current experimental work

The next route is:

```text
PipeWire JACK -> WineASIO -> RS_ASIO -> Rocksmith
```

It avoids relying on Rocksmith directly recognizing the physical cable by
having RS_ASIO inject an ASIO-backed RealTone-compatible endpoint.

Important constraints:

- The Bottle's current `sys-wine-11.0` runner is immutable inside Flatpak.
- `soda-9.0-1` is a mutable Wine 9 runner and is the script's target.
- WineASIO needs 32-bit installation because Rocksmith is 32-bit.
- RS_ASIO officially supports Steam builds. Deploying it to the current
  non-Steam Bottle is explicitly experimental.
- WineASIO and RS_ASIO were not present before this work.

The user installed these host WineASIO build dependencies:

```text
build-essential
git
pkg-config
wine32-tools:i386
libwine-dev:i386
libjack-jackd2-dev:i386
```

The configuration script preflight currently passes:

```bash
scripts/configure-experimental-asio.sh --bottle Rocksmith
```

When proceeding, ensure Rocksmith is closed and use:

```bash
scripts/configure-experimental-asio.sh \
  --bottle Rocksmith \
  --apply \
  --install-rs-asio \
  --yes
```

The script must:

- back up `bottle.yml`, `user.reg`, and `Rocksmith.ini`;
- switch the Bottle to the Soda runner;
- build and install WineASIO into the Soda runner and `syswow64`;
- register WineASIO with the Bottle;
- allow Flatpak access to `xdg-run/pipewire-0`;
- enable the PipeWire RealTone input profile;
- download the official RS_ASIO release and write its `RS_ASIO.ini`;
- leave logs and backups visible on failure.

## Known implementation details

- Use Bottles' Wine shell with `reg add ... /f` for registry values. The
  `bottles-cli reg add` command does not reliably update existing
  `REG_MULTI_SZ` values.
- Flatpak Bottles' temporary `$HOME` is not a reliable place for a persistent
  `.asoundrc`. Set the Wine ALSA output device to `pulse` directly instead.
- A PipeWire card can retain a stale `off` profile. `pactl set-card-profile`
  successfully changes the RealTone profile where `wpctl set-profile` did not.
- Current RS_ASIO defaults should use `WineASIO` for output and input channel
  zero; inspect `RS_ASIO-log.txt` after the first launch.
- The configuration app's Flatpak Wine setup was corrected in commit
  `78d3b91`; the experimental script was added in `dc1c41d`.

## Safety rules

- Never overwrite `~/.asoundrc`, PulseAudio configuration, or udev rules.
- Never edit Wine `user.reg` text directly.
- Never change runner, registry, or game files while Rocksmith is running.
- Preserve timestamped backups before every Bottle/game configuration change.
- Treat deployment of RS_ASIO to this Bottle as unsupported/experimental and
  surface its logs rather than claiming it works without verification.
