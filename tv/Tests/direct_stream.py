"""Exercise the simulator's Classic receiver using an independent ALAC encoder."""

import base64
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import tempfile
import time

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes


def encode_packet():
    # Four complete cycles in a 352-frame packet. Repeat it at a low level.
    with tempfile.TemporaryDirectory() as directory:
        file = Path(directory) / "tone.m4a"
        subprocess.run([
            "ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i",
            "sine=frequency=501.13636:sample_rate=44100", "-af",
            "atrim=end_sample=352,volume=0.05", "-ac", "2", "-sample_fmt", "s16p",
            "-c:a", "alac", file,
        ], check=True)
        probe = subprocess.check_output([
            "ffprobe", "-loglevel", "error", "-select_streams", "a", "-show_entries",
            "packet=pos,size,duration", "-of", "json", file,
        ])
        packet, = json.loads(probe)["packets"]
        assert int(packet["duration"]) == 352
        offset = int(packet["pos"])
        return file.read_bytes()[offset:offset + int(packet["size"])]


def b64(value):
    return base64.b64encode(value).decode().rstrip("=")


def play(tcp, udp):
    sequence = 0

    def request(method, headers="", body=""):
        nonlocal sequence
        sequence += 1
        tcp.sendall((
            f"{method} rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: {sequence}\r\n"
            f"{headers}Content-Length: {len(body)}\r\n\r\n{body}"
        ).encode())
        response = bytearray()
        while b"\r\n\r\n" not in response:
            part = tcp.recv(4096)
            assert part and len(response) < 16384, method
            response.extend(part)
        assert response.startswith(b"RTSP/1.0 200"), (method, response.splitlines()[0])
        return response.decode()

    public_key = serialization.load_pem_private_key(
        Path(".build/shairplay/airport.key").read_bytes(), None
    ).public_key()
    challenge = os.urandom(16)
    reply = request("OPTIONS", f"Apple-Challenge: {b64(challenge)}\r\n")
    signature = base64.b64decode(re.search(r"Apple-Response: (.+)\r", reply)[1] + "==")
    signed = public_key.recover_data_from_signature(signature, padding.PKCS1v15(), None)
    assert signed.startswith(challenge + socket.inet_aton("127.0.0.1"))

    key, iv = os.urandom(16), os.urandom(16)
    sealed = public_key.encrypt(key, padding.OAEP(
        mgf=padding.MGF1(hashes.SHA1()), algorithm=hashes.SHA1(), label=None
    ))
    request("ANNOUNCE", "Content-Type: application/sdp\r\n", (
        "v=0\r\nm=audio 0 RTP/AVP 96\r\na=rtpmap:96 AppleLossless\r\n"
        "a=fmtp:96 352 0 16 40 10 14 2 255 0 0 44100\r\n"
        f"a=rsaaeskey:{b64(sealed)}\r\na=aesiv:{b64(iv)}\r\n"
    ))
    port = udp.getsockname()[1]
    reply = request("SETUP", (
        f"Transport: RTP/AVP/UDP;unicast;mode=record;timing_port={port};control_port={port}\r\n"
    ))
    destination = ("127.0.0.1", int(re.search(r"server_port=(\d+)", reply)[1]))
    request("RECORD", "RTP-Info: seq=65400;rtptime=0\r\n")
    packet = encode_packet()
    encrypt = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    size = len(packet) // 16 * 16
    payload = encrypt.update(packet[:size]) + encrypt.finalize() + packet[size:]
    start = time.monotonic()
    for i in range(750):
        # Cross a sequence-number wrap before the first mixer report.
        header = struct.pack("!BBHII", 128, 96, (65400 + i) % 65536, i * 352, 101)
        udp.sendto(header + payload, destination)
        time.sleep(max(0, start + (i + 1) * 352 / 44100 - time.monotonic()))
    time.sleep(0.5)
    request("TEARDOWN")


if __name__ == "__main__":
    log = Path(sys.argv[1])
    offset = log.stat().st_size
    with socket.create_connection(("127.0.0.1", 15683), timeout=5) as tcp:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.bind(("127.0.0.1", 0))
            play(tcp, udp)
    # A successful handshake alone can leave both the player and visuals silent.
    reports = log.read_bytes()[offset:].decode(errors="replace")
    levels = re.findall(r"ChurnAudio .*input=(\S+) mixer=(\S+) head=(\S+)", reports)
    assert any(0.004 < float(src) < 0.005 and 0 < float(out) < 0.001 and float(head) > 44100
               for src, out, head in levels), reports[-1000:]
    print("Classic handshake, encrypted ALAC and simulator mixer passed.")
