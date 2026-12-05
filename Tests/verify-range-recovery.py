"""Regression for a seekable media origin dropping a socket mid-response.
Runs without real media, credentials, or a Chromecast.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import socket
import subprocess
import threading
import time
from urllib.parse import urlsplit

class Origin:
    def __init__(self, source, trace=None):
        self.payload = source.read_bytes()
        self.trace = trace
        self.requests = {}
        self.lock = threading.Lock()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), self.handler())
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def handler(self):
        origin = self
        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            def log_message(self, *_):
                pass
            def do_GET(self):
                case = urlsplit(self.path).path
                req = self.headers.get("Range")
                m = re.fullmatch(r"bytes=(\d+)-(\d*)", req or "")
                end = len(origin.payload)
                offset = int(m[1]) if m else 0
                end = min(end, int(m[2])+1) if m and m[2] else end
                if offset >= end:
                    self.send_error(416)
                    return
                threshold = 2 * 1024 * 1024
                with origin.lock:
                    rows = origin.requests.setdefault(case, [])
                    cut = not case.endswith("/clean.mkv") and case != "/native-clean.mkv" and not any(r["cut"] for r in rows) and offset <= threshold < end
                    rows.append({"offset": offset, "end": end, "cut": cut})
                    if origin.trace:
                        tmp = origin.trace.with_suffix(".tmp")
                        tmp.write_text(json.dumps(origin.requests))
                        tmp.replace(origin.trace)
                self.send_response(206 if m else 200)
                self.send_header("Content-Type","video/x-matroska")
                self.send_header("Accept-Ranges","bytes")
                self.send_header("Content-Length", str(end-offset))
                if m:
                    self.send_header("Content-Range",f"bytes {offset}-{end-1}/{len(origin.payload)}")
                self.send_header("Connection","close")
                self.end_headers()
                try:
                    self.wfile.write(origin.payload[offset:threshold if cut else end])
                    self.wfile.flush()
                    if cut:
                        self.connection.shutdown(socket.SHUT_WR)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                finally:
                    self.close_connection = True
        return Handler

def compare(path,video_only=True):
    report = subprocess.run(["ffprobe","-v","error",*(["-select_streams","v:0"] if video_only else []),"-show_entries",
        "packet=stream_index,pts_time,dts_time,duration_time,size,flags,data_hash","-show_packets","-show_data_hash","sha256","-of","json",str(path)],
        capture_output=True,text=True,check=True)
    return json.loads(report.stdout)["packets"]

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("fixture",type=Path)
    parser.add_argument("out",type=Path)
    parser.add_argument("--serve",action="store_true")
    parser.add_argument("--verify-native",type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True,exist_ok=True)
    if args.verify_native:
        native = args.verify_native
        requests = json.loads((args.out/"origin-trace.json").read_text())
        results = json.loads((native/"repair-range-report.json").read_text())
        clean = compare(native/"repair-range-clean.mkv",False)
        faulted = compare(native/"repair-range-fault.mkv",False)
        exact = clean == faulted
        counts = {i:sum(p["stream_index"]==i for p in clean) for i in range(3)}
        ranges = requests["/native-fault.mkv"]
        passed = (counts[0]==1728 and counts[1]>2000 and counts[2]==2 and exact and len(results)==2
                  and all(r.get("passed") for r in results)
                  and sum(row["cut"] for row in ranges)==1
                  and any(row["offset"]==2*1024*1024 for row in ranges))
        report = {"passed":passed,"identicalPackets":exact,"packetCounts":counts,"requests":requests,"native":results}
        (native/"repair-range-independent.json").write_text(json.dumps(report,indent=2))
        print(json.dumps(report))
        if not passed: raise SystemExit(1)
        return
    origin = Origin(args.fixture, args.out/"origin-trace.json" if args.serve else None)
    if args.serve:
        (args.out/"origin-port").write_text(str(origin.server.server_port))
        try:
            while True: time.sleep(2)
        finally:
            origin.close()
        return
    flags = ["-reconnect","1","-reconnect_on_network_error","1",
        "-reconnect_on_http_error","408,500,502,503,504","-reconnect_delay_max","2"]
    report = {}
    try:
        for name, fmt in (("clean",[]),("baseline",[]),("candidate",flags)):
            dest = args.out / (name+".mkv")
            p = subprocess.run(["ffmpeg","-v","warning","-nostdin","-y","-rw_timeout","15000000",*fmt,
                "-i",f"http://127.0.0.1:{origin.server.server_port}/{name}.mkv",
                "-map","0:v:0","-map","0:a:0","-map","0:s:0","-c","copy","-f","matroska",str(dest)],
                capture_output=True,text=True,timeout=45)
            report[name] = {"returncode":p.returncode,"log":p.stderr[-2000:],
                "requests":origin.requests.get("/"+name+".mkv",[])}
        clean = compare(args.out/"clean.mkv")
        for name in report:
            dest = args.out/(name+".mkv")
            packet_rows = compare(dest) if dest.exists() and dest.stat().st_size>10000 else []
            report[name].update(packetCount=len(packet_rows), sameVideo=packet_rows == clean,
                sameAll=dest.exists() and dest.stat().st_size>10000 and compare(dest,False)==compare(args.out/"clean.mkv",False))
        report["passed"] = (len(clean)==1728 and not report["baseline"]["sameVideo"]
            and any(st["cut"] for st in report["baseline"]["requests"])
            and report["candidate"]["returncode"]==0 and report["candidate"]["sameAll"]
            and any(st["cut"] for st in report["candidate"]["requests"])
            and any(st["offset"] == 2*1024*1024 for st in report["candidate"]["requests"]))
        print(json.dumps(report,indent=2))
        (args.out/"range-recovery.json").write_text(json.dumps(report,indent=2))
        if not report["passed"]:
            raise SystemExit(1)
    finally:
        origin.close()

if __name__ == "__main__":
    main()
