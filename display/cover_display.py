#!/usr/bin/env python3
"""Shows shairport-sync cover art on the Pirate Audio display and maps its buttons to AirPlay remote commands."""

import io
import os
import signal
import sys
import textwrap
import threading
from datetime import timedelta

import gpiod
import paho.mqtt.client as mqtt
import st7789
from gpiod.line import Bias, Edge
from PIL import Image, ImageDraw, ImageFont, ImageOps

TOPIC = "shairport"
SIZE = 240
FONT_SIZE = 22
TEXT_WIDTH = 18  # characters per line at FONT_SIZE
# Pirate Audio pinout: https://pinout.xyz/pinout/pirate_audio_line_out
LCD = dict(port=0, cs=1, dc=9, backlight=13, rotation=90, spi_speed_hz=80_000_000)
GPIO_CHIP = "/dev/gpiochip0"
# A, B, X, Y as (subtopic, payload). Y goes through MQTT too, so only the MQTT thread draws.
BUTTONS = {5: ("remote", "playpause"), 6: ("remote", "previtem"), 16: ("remote", "nextitem"), 24: ("display", "toggle")}
DEBOUNCE = timedelta(milliseconds=50)


class Screen:
    def __init__(self):
        self.lcd = st7789.ST7789(**LCD)
        self.font = ImageFont.load_default(FONT_SIZE)
        self.reset()

    def reset(self):
        self.active = False
        self.hidden = False
        self.cover = None
        self.text = {"title": "", "artist": ""}
        self.render()

    def on_message(self, _client, _userdata, msg):
        key = msg.topic.removeprefix(TOPIC + "/")
        if key == "cover":
            self.cover = load_cover(msg.payload)
        elif key in self.text:
            self.text[key] = msg.payload.decode(errors="replace")
        elif key == "active":
            if msg.payload != b"1":
                return self.reset()
            self.active = True
        elif key == "display":
            self.hidden = not self.hidden
        else:
            return
        self.render()

    def render(self):
        self.lcd.set_backlight(self.active and not self.hidden)
        if self.cover:
            return self.lcd.display(self.cover)
        image = Image.new("RGB", (SIZE, SIZE))
        if self.active:
            lines = [
                line
                for key in ("title", "artist")
                for line in textwrap.wrap(self.text[key], TEXT_WIDTH, max_lines=3, placeholder="…")
            ]
            ImageDraw.Draw(image).multiline_text(
                (SIZE / 2, SIZE / 2), "\n".join(lines), font=self.font, anchor="mm", align="center"
            )
        self.lcd.display(image)


def load_cover(data):
    """Returns the cover image, or None for a track without artwork (sent as an empty payload)."""
    try:
        return ImageOps.fit(Image.open(io.BytesIO(data)).convert("RGB"), (SIZE, SIZE))
    except OSError:
        return None


def exit_on_thread_crash(args):
    threading.__excepthook__(args)
    os._exit(1)  # let systemd restart us instead of running with a dead MQTT or button thread


def forward_buttons(client):
    settings = gpiod.LineSettings(edge_detection=Edge.FALLING, bias=Bias.PULL_UP, debounce_period=DEBOUNCE)
    with gpiod.request_lines(GPIO_CHIP, consumer="cover-display", config={tuple(BUTTONS): settings}) as lines:
        while True:
            for event in lines.read_edge_events():
                subtopic, payload = BUTTONS[event.line_offset]
                client.publish(f"{TOPIC}/{subtopic}", payload)


def main():
    threading.excepthook = exit_on_thread_crash
    screen = Screen()
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2)
    client.on_connect = lambda c, *_: c.subscribe(f"{TOPIC}/#")
    client.on_message = screen.on_message
    client.connect("localhost")
    client.loop_start()
    # Blank on stop: the panel keeps its last image across a reboot.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit())
    try:
        forward_buttons(client)
    finally:
        client.loop_stop()
        screen.reset()


if __name__ == "__main__":
    main()
