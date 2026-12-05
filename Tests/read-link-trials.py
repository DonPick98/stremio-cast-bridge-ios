"""Constrained synthetic receiver; connects only to the same-host simulator."""
import http.client
import json
import socket
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

docs, out = map(Path, sys.argv[1:3])
out.mkdir(exist_ok=True)
for name in ("control", "stalled"):
    ready = docs / f"link-{name}-ready.json"
    until = time.monotonic() + 150
    while not ready.exists() and time.monotonic() < until:
        if (docs / "link-app-report.json").exists():
            break
        time.sleep(0.15)
    if not ready.exists():
        continue
    endpoint = urlsplit(json.loads(ready.read_text())["url"])
    assert endpoint.scheme == "http" and endpoint.hostname == "127.0.0.1" and endpoint.username is None
    starts = time.monotonic()
    conn = http.client.HTTPConnection(endpoint.hostname, endpoint.port, timeout=55)
    row = {"status": 0, "bytes": 0, "stalls": [], "eof": False}
    began_read = starts
    try:
        conn.connect()
        # Stalls come from pausing read(), not a permanently undersized TCP window.
        conn.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 262144)
        conn.request("GET", endpoint.path, headers={"Connection": "close"})
        res = conn.getresponse()
        row["status"] = res.status
        row["cors"] = res.getheader("Access-Control-Allow-Origin")
        remaining = [(512 * 1024, 3.0), (2 * 1024 * 1024, 7.0)] if name == "stalled" else []
        with (out / f"{name}.mp4").open("wb") as file:
            while True:
                began_read = time.monotonic()
                data = res.read1(65536)
                if not data:
                    row["eof"] = True
                    break
                file.write(data)
                row["bytes"] += len(data)
                row["lastBytes"] = time.monotonic() - starts
                row.setdefault("firstBytes", time.monotonic() - starts)
                if remaining and row["bytes"] >= remaining[0][0]:
                    _, delay = remaining.pop(0)
                    began = time.monotonic()
                    time.sleep(delay)
                    row["stalls"].append({"atBytes": row["bytes"], "seconds": time.monotonic() - began})
                if name == "stalled":
                    time.sleep(len(data) / 1_600_000)
                # The native encoder emits a larger stream than the source.
                # 80 MB and 200 s are harness safety ceilings, not media gates.
                if time.monotonic() - starts > 200:
                    raise RuntimeError("capture wall-time limit exceeded")
                if row["bytes"] > 80_000_000:
                    raise RuntimeError("capture byte limit exceeded")
    except (OSError, http.client.HTTPException, RuntimeError) as exc:
        row["error"] = type(exc).__name__
        row["lastReadWait"] = time.monotonic() - began_read
        if isinstance(exc, RuntimeError): row["limit"] = str(exc)
    finally:
        conn.close()
        row["seconds"] = time.monotonic() - starts
        (out / f"{name}-transfer.json").write_text(json.dumps(row))
        tmp = docs / f"link-{name}-done.tmp"
        tmp.write_text(json.dumps(row))
        tmp.replace(docs / f"link-{name}-done.json")
