import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import time

port_probe = socket.socket()
port_probe.bind(("127.0.0.1", 0))
port = port_probe.getsockname()[1]
port_probe.close()
java = os.environ.get("JAVA_HOME", "/Applications/Android Studio.app/Contents/jbr/Contents/Home")
server = subprocess.Popen(
    [str(Path(java) / "bin/java"), "-cp", sys.argv[1], "com.portalcam.ServerSmoke", str(port)],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
)
token = secrets.token_hex(32)
wrong_token = token[:-1] + ("1" if token[-1] == "0" else "0")
path = "/frame.jpg"
status_path = "/status"


def request(target, authorization=token, method="GET"):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        headers = {"Authorization": f"Bearer {authorization}"} if authorization else {}
        connection.request(method, target, headers=headers)
        reply = connection.getresponse()
        return reply.status, dict(reply.getheaders()), reply.read()
    finally:
        connection.close()


def publish(previous=None):
    server.stdin.write(b"f")
    server.stdin.flush()
    for _ in range(20):
        state, headers, payload = request(path)
        if state == 200 and headers["X-Frame-Sequence"] != previous:
            assert headers["Content-Type"] == "image/jpeg"
            assert headers["Cache-Control"] == "no-store"
            assert payload.startswith(b"\xff\xd8") and payload.endswith(b"\xff\xd9")
            return headers["X-Frame-Sequence"]
        time.sleep(0.05)
    raise AssertionError("No fresh JPEG")


try:
    server.stdin.write(token.encode("ascii") + b"\n")
    server.stdin.flush()
    assert server.stdout.readline().strip() == b"ready"
    assert request("/viewer", None)[0] == 200
    assert request(path, None)[0] == 404
    assert request(status_path, None)[0] == 404
    assert request("/controls", None)[0] == 404
    assert request("/controls/zoom/150", None, "PUT")[0] == 404
    assert request("/controls/zoom/150")[0] == 404
    settings = json.loads(request("/controls")[2])
    assert settings["values"]["zoom"] == 100
    assert settings["whiteBalanceModes"] == [1, 5]
    assert settings["exposureStep"] == 0.5
    for target in ["/controls/zoom/201", "/controls/autoFrame/1", "/controls/exposure/-4", "/controls/whiteBalance/2"]:
        assert request(target, method="PUT")[0] == 422
    assert json.loads(request("/controls/zoom/150", method="PUT")[2])["values"]["zoom"] == 150
    assert json.loads(request("/controls/exposure/-2", method="PUT")[2])["values"]["exposure"] == -2
    assert request(path, wrong_token)[0] == 404
    assert request(path)[0] == 503
    initial = publish()
    assert publish(initial) != initial
    state, headers, payload = request(status_path)
    assert state == 200 and payload == b""
    assert int(headers["X-Frames-Served"]) >= 2
    assert request(status_path)[1]["X-Frames-Served"] == headers["X-Frames-Served"]
    time.sleep(1.6)
    assert request(path)[0] == 503
    publish()
    server.stdin.write(b"c")
    server.stdin.flush()
    for _ in range(20):
        if request(path)[0] == 503:
            break
        time.sleep(0.05)
    else:
        raise AssertionError("Clearing frames left an image available")
    sockets = subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-Fn"], text=True,
    )
    assert [line for line in sockets.splitlines() if line.startswith("n")] == [f"n127.0.0.1:{port}"]
    print("PASS: authenticated settings and range checks, fresh JPEGs, sequence, stale and cleared frames, loopback binding.")
finally:
    if server.poll() is None:
        server.stdin.write(b"q")
        server.stdin.flush()
        server.wait(timeout=5)

try:
    with socket.create_connection(("127.0.0.1", port), timeout=1):
        raise AssertionError("Server is still listening")
except ConnectionRefusedError:
    print("PASS: stopped listener.")
