#!/usr/bin/env python3
"""Serves a looping test video over RTSP on this Mac, for trying Porthole without a camera.

    Scripts/test-stream.py                     # colour bars, H.264, rtsp://127.0.0.1:8554/test
    Scripts/test-stream.py --codec h265
    Scripts/test-stream.py --input clip.mp4    # the first 20 seconds of any video file
    Scripts/test-stream.py --port 8555         # a second stream for a second window

Needs ffmpeg. ffmpeg encodes the video once into RTP packets; this script then replays
those packets to every client that connects. It only understands what Porthole sends
(RTP inside the RTSP connection), so it is a test tool, not a general RTSP server.
"""
import argparse
import socket
import struct
import subprocess
import threading
import time

parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
parser.add_argument("--codec", choices=["h264", "h265"], default="h264")
parser.add_argument("--port", type=int, default=8554)
parser.add_argument("--width", type=int, default=1280, help="picture width; run two with different widths and ports to act as one camera's two streams")
parser.add_argument("--input", help="video file to play instead of colour bars")
parser.add_argument("--seconds", type=int, default=20, help="length of the loop")
args = parser.parse_args()


def encode():
    """Runs ffmpeg and returns (sdp text, list of RTP packets)."""
    receiver = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    receiver.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
    receiver.bind(("127.0.0.1", 0))
    receiver.settimeout(0.5)
    rtp_port = receiver.getsockname()[1]

    source = ["-i", args.input] if args.input else ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30"]
    encoder = "libx264" if args.codec == "h264" else "libx265"
    command = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-re", *source, "-t", str(args.seconds),
        "-an", "-c:v", encoder, "-preset", "ultrafast", "-g", "30", "-bf", "0", "-b:v", "3M",
        "-pix_fmt", "yuv420p", "-vf", f"scale={args.width}:-2", "-sdp_file", "/dev/stdout",
        "-f", "rtp", f"rtp://127.0.0.1:{rtp_port}?pkt_size=1400",
    ]
    print(f"Encoding {args.seconds} seconds of {args.codec} video (takes {args.seconds} seconds)...", flush=True)
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    packets = []
    while True:
        try:
            packets.append(receiver.recv(65536))
        except socket.timeout:
            if process.poll() is not None:
                break
    sdp = process.stdout.read().decode()
    if process.returncode != 0 or not packets:
        raise SystemExit("ffmpeg failed. Is it installed, and can it read the input file?")
    # Keep only the video section and say how to address the track.
    lines = [line for line in sdp.splitlines() if line.startswith(("v=", "o=", "s=", "t=", "m=video", "a=rtpmap", "a=fmtp"))]
    return "\r\n".join(lines + ["a=control:trackID=0"]) + "\r\n", packets


def stream(client, packets):
    """Replays the packets forever at their original pace, with timestamps that keep growing."""
    first = struct.unpack(">I", packets[0][4:8])[0]
    span = struct.unpack(">I", packets[-1][4:8])[0] - first + 3000
    started = time.time()
    sequence = 0
    loop = 0
    try:
        while True:
            for packet in packets:
                ticks = struct.unpack(">I", packet[4:8])[0] - first + loop * span
                delay = started + ticks / 90000 - time.time()
                if delay > 0:
                    time.sleep(delay)
                header = packet[:2] + struct.pack(">HI", sequence & 0xFFFF, ticks & 0xFFFFFFFF)
                sequence += 1
                data = header + packet[8:]
                client.sendall(b"$\x00" + struct.pack(">H", len(data)) + data)
            loop += 1
    except OSError:
        pass


def serve(client, address, sdp, packets):
    print(f"Client connected from {address[0]}", flush=True)
    buffer = b""
    while True:
        try:
            chunk = client.recv(4096)
        except OSError:
            return
        if not chunk:
            return
        buffer += chunk
        while b"\r\n\r\n" in buffer:
            head, buffer = buffer.split(b"\r\n\r\n", 1)
            lines = head.decode(errors="replace").split("\r\n")
            method, url = (lines[0].split(" ") + [""])[:2]
            cseq = next((l.split(":", 1)[1].strip() for l in lines if l.lower().startswith("cseq")), "0")
            reply = f"RTSP/1.0 200 OK\r\nCSeq: {cseq}\r\n"
            body = ""
            if method == "OPTIONS":
                reply += "Public: OPTIONS, DESCRIBE, SETUP, PLAY, TEARDOWN\r\n"
            elif method == "DESCRIBE":
                body = sdp
                reply += f"Content-Base: {url}/\r\nContent-Type: application/sdp\r\nContent-Length: {len(body)}\r\n"
            elif method == "SETUP":
                reply += "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\nSession: 1;timeout=60\r\n"
            elif method == "PLAY":
                reply += "Session: 1\r\n"
            try:
                client.sendall((reply + "\r\n" + body).encode())
            except OSError:
                return
            if method == "PLAY":
                threading.Thread(target=stream, args=(client, packets), daemon=True).start()
            if method == "TEARDOWN":
                client.close()
                return


sdp, packets = encode()
listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
# Only this Mac can connect.
listener.bind(("127.0.0.1", args.port))
listener.listen(8)
print(f"Serving rtsp://127.0.0.1:{args.port}/test  (Ctrl-C to stop)", flush=True)
try:
    while True:
        client, address = listener.accept()
        threading.Thread(target=serve, args=(client, address, sdp, packets), daemon=True).start()
except KeyboardInterrupt:
    print()
