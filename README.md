# RealTone Setup

This repository contains a setup script to configure Rocksmith's RealTone Cable for use with Wine/Bottles on Linux (specifically tested on Lubuntu).

## What it does

The `rocksmith-wine-setup.sh` script automates the configuration of:

- Detecting the RealTone Cable USB device
- Configuring PulseAudio for low-latency audio with the RealTone Cable as source
- Setting up ALSA passthrough
- Configuring Wine registry in the Bottles prefix for audio
- Patching Rocksmith.ini inside the bottle
- Setting udev rules for non-root access to the cable

## Prerequisites

- Lubuntu (or similar Ubuntu-based distro) with PulseAudio
- Bottles (Flatpak or native installation)
- Rocksmith installed in a Wine bottle
- RealTone Cable plugged in

## Usage

1. Make the script executable: `chmod +x rocksmith-wine-setup.sh`
2. Run the script: `./rocksmith-wine-setup.sh`
3. Follow the prompts to select your bottle.

## Requirements

The script will install necessary packages: pulseaudio, pavucontrol, alsa-utils, libasound2-plugins, winbind.

Run as normal user, not root.