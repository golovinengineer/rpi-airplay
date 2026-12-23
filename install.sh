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

# Pirate Audio: I2S DAC instead of onboard/HDMI audio, GPIO25 enables the DAC.
reboot=
[ -f "$CONFIG_TXT.orig" ] || sudo cp "$CONFIG_TXT" "$CONFIG_TXT.orig"
if grep -qxE 'dtparam=audio=on|dtoverlay=vc4-kms-v3d' "$CONFIG_TXT"; then
  sudo sed -i -e 's/^dtparam=audio=on$/dtparam=audio=off/' \
    -e 's/^dtoverlay=vc4-kms-v3d$/dtoverlay=vc4-kms-v3d,noaudio/' "$CONFIG_TXT"
  reboot=1
fi
missing=$(for line in dtoverlay=hifiberry-dac gpio=25=op,dh; do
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
  libavutil-dev libavcodec-dev libavformat-dev libmosquitto-dev mosquitto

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

sudo install -m 644 "$HERE/shairport-sync.conf" /etc/shairport-sync.conf
sudo install -m 644 "$HERE/wifi-powersave-off.conf" /etc/NetworkManager/conf.d/
sudo install -m 644 -D "$HERE/systemd/nqptp-restart.conf" /etc/systemd/system/nqptp.service.d/restart.conf

sudo systemctl daemon-reload
sudo systemctl enable mosquitto nqptp shairport-sync
sudo systemctl restart mosquitto nqptp shairport-sync

[ -z "$reboot" ] || echo "Boot config changed: reboot to apply."
