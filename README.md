# rpi-airplay

AirPlay 2 receiver on a Raspberry Pi 4 with a [Pimoroni Pirate Audio Line-out](https://shop.pimoroni.com/products/pirate-audio-line-out) HAT.
It appears in AirPlay under a name you choose, shows the album cover on the HAT's 240×240 display, and its buttons control playback.

| Button | Action |
| --- | --- |
| A | play / pause |
| B | previous track |
| X | next track |
| Y | display on / off for the current session |

## Versions

| Component | Version | Source |
| --- | --- | --- |
| OS | Raspberry Pi OS Lite 64-bit (Debian 13 trixie) | |
| [Shairport Sync](https://github.com/mikebrady/shairport-sync) | 5.9 | built from source with AirPlay 2, ALSA, soxr, Avahi, OpenSSL, metadata and MQTT |
| [NQPTP](https://github.com/mikebrady/nqptp) | 1.2.9 | built from source |
| Mosquitto | 2.0 | apt, listening on localhost only |
| [st7789](https://github.com/pimoroni/st7789-python) | 1.0.1 | pip, in `/opt/cover-display/venv` |

## How it works

```
iPhone ──AirPlay 2──▶ shairport-sync ──ALSA hw:sndrpihifiberry──▶ PCM5100A DAC ──▶ line out
                           │  ▲
               cover, title│  │playpause / nextitem / previtem
                           ▼  │
                      mosquitto (localhost)
                           │  ▲
                           ▼  │
                cover-display.service ──SPI──▶ ST7789 display
                      ▲ GPIO 5, 6, 16, 24 (buttons)
```

The display service is a separate low-priority process, so if it crashes, audio keeps playing.
When no session is active (10 s after playback stops), the DAC is muted via GPIO25 to cut idle hiss, and the backlight is off. If a track has no artwork, its title and artist are shown instead.

## Install

On the Pi:

```sh
git clone https://github.com/golovinengineer/rpi-airplay.git
cd rpi-airplay
AIRPLAY_NAME="Kitchen Speaker" ./install.sh   # reboot afterwards if it says so
```

Without `AIRPLAY_NAME` the name stays as installed, or is "Pirate Audio Speaker" on a first install.

The compile takes a few minutes with `JOBS=2` (the default, to keep a Pi without a heatsink cool).

## Changed files on the Pi

| File | Change |
| --- | --- |
| `/boot/firmware/config.txt` | `dtparam=audio=off`, `dtoverlay=vc4-kms-v3d,noaudio`, and `dtparam=spi=on`, `dtoverlay=spi0-2cs,no_miso` (frees GPIO9 for the display), `dtoverlay=hifiberry-dac`, `gpio=25=op,dl` (DAC muted from boot) appended. The original is kept in `config.txt.orig` |
| `/etc/shairport-sync.conf` | [`shairport-sync.conf`](shairport-sync.conf) with the AirPlay name filled in |
| `/etc/NetworkManager/conf.d/wifi-powersave-off.conf` | [`wifi-powersave-off.conf`](wifi-powersave-off.conf) |
| `/etc/systemd/system/nqptp.service.d/restart.conf` | [`systemd/nqptp-restart.conf`](systemd/nqptp-restart.conf): restart on failure |
| `/etc/systemd/system/shairport-sync.service.d/gpio.conf` | [`systemd/shairport-sync-gpio.conf`](systemd/shairport-sync-gpio.conf): lets shairport-sync mute the DAC |
| `/etc/systemd/system/cover-display.service` | [`systemd/cover-display.service`](systemd/cover-display.service) |
| `/opt/cover-display/` | [`display/cover_display.py`](display/cover_display.py) and its venv |
| `/usr/local/bin/{shairport-sync,nqptp}` and their units in `/lib/systemd/system` | installed by `make install`; sources in `~/src` |

## Read-only mode

The root filesystem runs on a RAM overlay (`overlayroot=tmpfs`) and `/boot/firmware` is mounted read-only, so pulling the power can't corrupt the SD card.
Anything changed on the Pi is lost at the next reboot, so make changes like this:

```sh
sudo raspi-config nonint do_overlayfs 1 && sudo reboot   # writable root
sudo mount -o remount,rw /boot/firmware                  # only if config.txt must change
git pull && ./install.sh                                 # or apt upgrade, etc.
sudo raspi-config nonint do_overlayfs 0 && sudo reboot   # read-only again
```

## Update

Change `SHAIRPORT_TAG` or `NQPTP_TAG` in [`install.sh`](install.sh), then run `git pull && ./install.sh` on the Pi with [read-only mode](#read-only-mode) off.
A build is skipped if that tag is already installed.

## Roll back

- **To an earlier version:** set the old tag in `install.sh` and run it again.
- **Remove everything:**

  ```sh
  sudo systemctl disable --now cover-display shairport-sync nqptp
  (cd ~/src/shairport-sync && sudo make uninstall); (cd ~/src/nqptp && sudo make uninstall)
  sudo rm -rf /opt/cover-display /etc/systemd/system/cover-display.service /etc/systemd/system/{nqptp,shairport-sync}.service.d \
    /etc/shairport-sync.conf /etc/NetworkManager/conf.d/wifi-powersave-off.conf
  sudo cp /boot/firmware/config.txt.orig /boot/firmware/config.txt
  sudo reboot
  ```
