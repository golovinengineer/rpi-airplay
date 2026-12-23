#!/bin/bash
# Sets up a Raspberry Pi with a Pirate Audio Line-out HAT as an AirPlay 2 receiver.
# Run on the Pi from a checkout of this repo. Re-running is safe; builds are skipped when up to date.
set -euo pipefail

NQPTP_TAG=1.2.9
SHAIRPORT_TAG=5.9
JOBS=${JOBS:-2} # the Pi has no heatsink: keep compile load moderate
SRC=$HOME/src
CONFIG_TXT=/boot/firmware/config.txt
HERE=$(cd "$(dirname "$0")" && pwd)
# AirPlay name: $AIRPLAY_NAME, else the one already installed, else a default.
NAME=${AIRPLAY_NAME:-$(sed -n 's/^\tname = "\(.*\)";.*/\1/p' /etc/shairport-sync.conf 2>/dev/null || true)}
NAME=${NAME:-Pirate Audio Speaker}
[[ $NAME != *[\"\\]* ]] || { echo 'AIRPLAY_NAME must not contain " or \' >&2; exit 1; }

# Pirate Audio: I2S DAC instead of onboard/HDMI audio. GPIO25 is the DAC's mute: low from boot, shairport-sync unmutes.
# The display uses SPI0 CE1 with DC on GPIO9, so SPI0 must not claim MISO (GPIO9).
reboot=
[ -f "$CONFIG_TXT.orig" ] || sudo cp "$CONFIG_TXT" "$CONFIG_TXT.orig"
if grep -qxE 'dtparam=audio=on|dtoverlay=vc4-kms-v3d|gpio=25=op,dh' "$CONFIG_TXT"; then
  sudo sed -i -e 's/^dtparam=audio=on$/dtparam=audio=off/' \
    -e 's/^dtoverlay=vc4-kms-v3d$/dtoverlay=vc4-kms-v3d,noaudio/' -e 's/^gpio=25=op,dh$/gpio=25=op,dl/' "$CONFIG_TXT"
  reboot=1
fi
missing=$(for line in dtparam=spi=on dtoverlay=spi0-2cs,no_miso dtoverlay=hifiberry-dac gpio=25=op,dl; do
  grep -qxF "$line" "$CONFIG_TXT" || echo "$line"
done)
if [ -n "$missing" ]; then
  printf '[all]\n%s\n' "$missing" | sudo tee -a "$CONFIG_TXT" >/dev/null
  reboot=1
fi

sudo apt-get purge -y shairport-sync # the distro build is AirPlay 1 only
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential git autoconf automake libtool xxd systemd-dev \
  libpopt-dev libconfig-dev libasound2-dev avahi-daemon libavahi-client-dev libssl-dev libsoxr-dev \
  libplist-dev libplist-utils libsodium-dev uuid-dev libgcrypt-dev \
  libavutil-dev libavcodec-dev libavformat-dev libmosquitto-dev mosquitto \
  python3-venv python3-pil python3-numpy python3-paho-mqtt python3-spidev python3-libgpiod

# build REPO TAG CONFIGURE_ARGS...: builds and installs a mikebrady project at TAG.
build() {
  local repo=$1 tag=$2 dir=$SRC/$1
  shift 2
  [ -f "$dir/.installed-$tag" ] && return
  [ -d "$dir" ] || git clone "https://github.com/mikebrady/$repo.git" "$dir"
  git -C "$dir" fetch --tags
  git -C "$dir" checkout -q "$tag"
  (cd "$dir" && rm -f .installed-* && autoreconf -fi && ./configure "$@" &&
    make clean && nice make -j"$JOBS" && sudo make install && touch ".installed-$tag")
}

build nqptp "$NQPTP_TAG" --with-systemd-startup
build shairport-sync "$SHAIRPORT_TAG" --sysconfdir=/etc --with-systemd-startup \
  --with-alsa --with-soxr --with-avahi --with-ssl=openssl --with-airplay-2 \
  --with-metadata --with-mqtt-client
shairport-sync -V | grep -q AirPlay2 || { echo "shairport-sync was built without AirPlay 2" >&2; exit 1; }

conf=$(<"$HERE/shairport-sync.conf")
printf '%s\n' "${conf//@AIRPLAY_NAME@/"$NAME"}" | sudo tee /etc/shairport-sync.conf >/dev/null
sudo install -m 644 "$HERE/wifi-powersave-off.conf" /etc/NetworkManager/conf.d/

sudo python3 -m venv --system-site-packages /opt/cover-display/venv
sudo /opt/cover-display/venv/bin/pip install -q st7789==1.0.1
sudo install -m 644 "$HERE/display/cover_display.py" /opt/cover-display/
sudo install -m 644 "$HERE/systemd/cover-display.service" /etc/systemd/system/
sudo install -m 644 -D "$HERE/systemd/nqptp-restart.conf" /etc/systemd/system/nqptp.service.d/restart.conf
sudo install -m 644 -D "$HERE/systemd/shairport-sync-gpio.conf" /etc/systemd/system/shairport-sync.service.d/gpio.conf

sudo systemctl daemon-reload
sudo systemctl enable mosquitto nqptp shairport-sync cover-display
sudo systemctl restart mosquitto nqptp shairport-sync cover-display

[ -z "$reboot" ] || echo "Boot config changed: reboot to apply."
