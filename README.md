# RealTone Setup

RealTone Setup is a safe desktop assistant for using the Rocksmith RealTone Cable with Wine and Bottles on Linux.

## Current milestone

The Rust/GTK application is currently a **read-only diagnostic**. It reports:

- Whether PipeWire or PulseAudio compatibility is active
- The RealTone cable, strictly identified by USB ID `12ba:00ff`
- ALSA capture devices
- Flatpak and native Bottles prefixes
- Existing ALSA configuration that later steps must preserve

It does not change ALSA, PipeWire, Wine, Bottles, udev, or package configuration.

## Run

The read-only diagnostic also works in a terminal:

```bash
cargo run
```

For the GTK interface, install the GTK 4 development headers, then run:

```bash
cargo run --features gui
```

## Legacy script

`legacy/rocksmith-wine-setup.sh` is retained as research context only. It targets a legacy PulseAudio workflow and must not be run on a PipeWire system without the redesign work tracked in this application.

## Experimental ASIO bridge

`scripts/configure-experimental-asio.sh` configures the experimental PipeWire
JACK -> WineASIO -> RS_ASIO path for a Flatpak Bottles prefix. It is
backup-first and defaults to preflight-only:

```bash
scripts/configure-experimental-asio.sh --bottle Rocksmith
```

Use `--apply --install-deps --install-rs-asio` only after reviewing its help
and closing Rocksmith. RS_ASIO officially supports Steam builds; deploying it
to another build is experimental.