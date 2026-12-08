"""Private AirPlay bridge. Only advertise while the paired TV is connected."""
import asyncio
import base64
import hmac
import json
import os
from pathlib import Path
import ssl
import tempfile
import time
from xml.etree import ElementTree

IMAGE = "mikebrady/shairport-sync:5.6.3-classic"
CONTAINER = "churn-airplay"
BLOCK = 882 * 4  # 20 ms of interleaved stereo, 44.1 kHz, S16_LE
MAX_ART = 2 * 1024 * 1024
PIPE_LIMIT = 3 * 1024 * 1024  # Allow for base64, line breaks and XML.
START = r"""
sed -i "/^\[server\]/a allow-interfaces=$INTERFACE" /etc/avahi/avahi-daemon.conf
dbus-uuidgen --ensure
dbus-daemon --system
avahi-daemon --daemonize --no-chroot
# The default software mixer attenuates ordinary iPhone levels almost to silence.
cat > /tmp/churn.conf <<EOF
general = { volume_range_db = 36; volume_control_profile = "flat"; };
metadata = {
    enabled = "yes";
    include_cover_art = "yes";
    pipe_name = "/tmp/churn-metadata";
};
EOF
exec shairport-sync -c /tmp/churn.conf -a Churn -p 15681 -o stdout
"""


async def relay(output, writer):
    # A zero tag is a heartbeat. Never splice a partial stereo block into a new packet.
    while True:
        try:
            block = await asyncio.wait_for(output.readexactly(BLOCK), 1)
        except TimeoutError:
            writer.write(b"\x00")
        else:
            writer.write(b"\x01" + block)
        await asyncio.wait_for(writer.drain(), 3)


async def watch_tv(reader):
    # A successful TCP write only proves that the kernel buffered it.
    # Expect a heartbeat every three seconds, including during playback.
    while await asyncio.wait_for(reader.read(1), 12) == b"\x00":
        pass


class NowPlaying:
    """Collect one AirPlay metadata group before updating the TV."""
    def __init__(self, writer):
        self.writer = writer
        self.pending = {}
        self.pending_time = None
        self.current = {}
        self.track_time = self.picture_time = None
        self.early_picture = None
        self.picture_timer = None
        self.progress = None
        self.has_media = False

    async def read(self, pipe):
        try:
            await self.read_items(pipe)
        finally:
            self.cancel_picture()

    async def read_items(self, pipe):
        while True:
            try:
                entry = await pipe.readuntil(b"</item>")
            except asyncio.LimitOverrunError as error:
                # Discard oversized artwork without stopping playback.
                await pipe.readexactly(error.consumed)
                continue
            try:
                item = ElementTree.fromstring(entry)
                tag = bytes.fromhex(item.findtext("type", "") + item.findtext("code", ""))
                if tag in (b"coreminm", b"coreasar", b"coreastm", b"ssncprgr",
                           b"ssncmdst", b"ssncpcst", b"ssncPICT"):
                    value = base64.b64decode(item.findtext("data", ""))
                else:
                    value = b""
                self.update(tag, value)
                await self.writer.drain()
            except (ValueError, OverflowError, ElementTree.ParseError):
                continue

    def update(self, tag, value):
        if tag == b"ssncmdst":
            self.pending = {}
            self.pending_time = value
        elif tag in (b"coreminm", b"coreasar"):
            field = "title" if tag == b"coreminm" else "artist"
            self.pending[field] = " ".join(value.decode("utf-8", "replace").split())[:512]
        elif tag == b"coreastm" and len(value) == 4:
            milliseconds = int.from_bytes(value, "big")
            if 0 < milliseconds < 86_400_000:
                self.pending["duration"] = milliseconds / 1000
        elif tag == b"ssncmden":
            if "title" in self.pending or "artist" in self.pending:
                if self.pending != self.current:
                    self.publish(self.pending | self.matching_progress())
                    self.progress = None
                    self.current = self.pending
                self.track_time = self.pending_time
                if self.early_picture and self.early_picture[0] in (b"", self.track_time):
                    self.flush_picture()
            self.pending = {}
            self.pending_time = None
        elif tag == b"ssncpcst":
            self.picture_time = value
        elif tag == b"ssncPICT" and len(value) <= MAX_ART:
            # Pictures and text can arrive in either order for the same RTP time.
            self.cancel_picture()
            if not self.picture_time:
                # Allow an untimed picture to follow its title on the wire even
                # when the sender sends it first. Also support art-only changes.
                self.early_picture = (b"", value)
                self.picture_timer = asyncio.get_running_loop().call_later(0.6, self.show_untimed_picture)
            elif self.picture_time == self.pending_time or self.picture_time != self.track_time:
                self.early_picture = (self.picture_time, value)
            else:
                self.picture(value)
        elif tag == b"ssncprgr":
            # Classic AirPlay uses wrapping 32-bit timestamps at 44.1 kHz.
            start, now, end = (int(float(part)) for part in value.split(b"/"))
            length = (end - start) % (1 << 32)
            position = (now - start) % (1 << 32)
            if 0 < length < 86_400 * 44100 and position <= length:
                timing = {"elapsed": position / 44100, "duration": length / 44100}
                self.progress = (start, length, timing, time.monotonic())
                self.publish(timing)
        elif tag in (b"ssncpend", b"ssncaend"):
            self.pending = {}
            self.pending_time = None
            self.cancel_picture()
            self.track_time = self.picture_time = self.progress = None
            if self.has_media:
                self.publish({})
            self.current = {}
            self.has_media = False

    def matching_progress(self):
        if not self.progress:
            return {}
        start, length, timing, received = self.progress
        duration = self.pending.get("duration", timing["duration"])
        if time.monotonic() - received >= 2 or abs(duration - timing["duration"]) >= 1:
            return {}

        def in_range(stamp):
            # AirPlay timestamps wrap at 32 bits. Exclude the end of the track.
            return stamp and stamp.isdigit() and (int(stamp) - start) % (1 << 32) < length

        # A skip can land inside the old track's time range. Equal lengths also
        # don't identify a song. Wait for fresh progress when ownership is unclear.
        if self.current and in_range(self.track_time):
            return {}
        if (self.current or self.pending_time) and not in_range(self.pending_time):
            return {}
        return timing

    def show_untimed_picture(self):
        self.picture_timer = None
        # Support artwork-only streams. Retain the cover if a delayed title
        # could clear it, then send it again after that title.
        self.flush_picture(retain=not self.current or self.pending_time is not None)

    def cancel_picture(self):
        if self.picture_timer:
            self.picture_timer.cancel()
            self.picture_timer = None
        self.early_picture = None

    def flush_picture(self, *, retain=False):
        if self.early_picture and not self.writer.is_closing():
            self.picture(self.early_picture[1])
        if not retain:
            self.cancel_picture()

    def picture(self, data):
        self.has_media = True
        self.writer.write(b"\x03" + len(data).to_bytes(4, "big") + data)

    def publish(self, track):
        if not self.writer.is_closing():
            self.has_media = True
            payload = json.dumps(track, ensure_ascii=False).encode()
            # Queue the entire frame at once so it can't split a PCM frame.
            self.writer.write(b"\x02" + len(payload).to_bytes(2, "big") + payload)


async def receiver(reader, writer, interface):
    with tempfile.TemporaryDirectory(prefix="churn-") as directory:
        path = Path(directory) / "metadata"
        os.mkfifo(path, 0o600)
        # Hold both ends so startup and gaps between streams never signal EOF.
        with os.fdopen(os.open(path, os.O_RDWR | os.O_NONBLOCK), "rb", buffering=0) as fifo:
            pipe = asyncio.StreamReader(limit=PIPE_LIMIT)
            transport, _ = await asyncio.get_running_loop().connect_read_pipe(
                lambda: asyncio.StreamReaderProtocol(pipe), fifo)
            try:
                await run_airplay(reader, writer, interface, path, pipe)
            finally:
                transport.close()


async def run_airplay(reader, writer, interface, path, pipe):
    proc = await asyncio.create_subprocess_exec(
        "docker", "run", "--rm", "--name", CONTAINER, "--network", "host",
        "--security-opt", "no-new-privileges", "-e", f"INTERFACE={interface}",
        "--mount", f"type=bind,src={path},dst=/tmp/churn-metadata",
        "--entrypoint", "sh", IMAGE, "-ec", START,
        stdout=asyncio.subprocess.PIPE)
    try:
        writer.write(b"CHN4")
        tasks = [
            asyncio.create_task(relay(proc.stdout, writer)),
            asyncio.create_task(NowPlaying(writer).read(pipe)),
            asyncio.create_task(watch_tv(reader)),
        ]
        try:
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in done:
                task.result()
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
    finally:
        if proc.returncode is None:
            proc.terminate()
        await proc.communicate()
        # Also handle a Docker client that exited before forwarding SIGTERM.
        await (await asyncio.create_subprocess_exec(
            "docker", "stop", "-t", "2", CONTAINER,
            stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)).wait()


async def main():
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain("server.pem", "server.key")
    key = Path("token").read_bytes()
    assert len(key) == 32
    active = asyncio.Lock()

    async def client(reader, writer):
        try:
            token = await asyncio.wait_for(reader.readexactly(32), 4)
            if hmac.compare_digest(token, key) and not active.locked():
                async with active:
                    await receiver(reader, writer, os.environ["INTERFACE"])
        except (OSError, TimeoutError, asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()

    server = await asyncio.start_server(client, os.environ["ADDRESS"], 15682,
                                        ssl=tls, ssl_handshake_timeout=5)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
