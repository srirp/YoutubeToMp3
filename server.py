#!/usr/bin/env python3
"""
YouTube -> MP3 server for the iPhone web app.

Setup:
    pip install yt-dlp flask
    brew install ffmpeg

Run:
    python server.py
Then open the printed http://<mac-ip>:8000 URL in Safari on your iPhone
(same Wi-Fi) and use Share > Add to Home Screen.

Only download content you own, that is in the public domain, or that is
licensed (e.g. Creative Commons) for download.
"""
import socket
import threading
import uuid
from pathlib import Path

from flask import Flask, jsonify, request, send_from_directory
from yt_dlp import YoutubeDL

OUT_DIR = Path("~/Music/youtube").expanduser()
OUT_DIR.mkdir(parents=True, exist_ok=True)
app = Flask(__name__, static_folder="static", static_url_path="")
jobs = {}


def run_job(job_id, url, quality):
    job = jobs[job_id]

    def hook(d):
        if d["status"] == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate")
            if total:
                job["progress"] = d["downloaded_bytes"] / total * 100
        elif d["status"] == "finished":
            job["message"] = "Converting to MP3…"

    opts = {
        "format": "bestaudio/best",
        "outtmpl": str(OUT_DIR / job_id / "%(title)s.%(ext)s"),
        "postprocessors": [
            {"key": "FFmpegExtractAudio", "preferredcodec": "mp3", "preferredquality": quality},
            {"key": "FFmpegMetadata"},
        ],
        "progress_hooks": [hook],
        "ignoreerrors": True,
        "quiet": True,
        "no_warnings": True,
    }
    try:
        with YoutubeDL(opts) as ydl:
            ydl.download([url])
        files = sorted(p.name for p in (OUT_DIR / job_id).glob("*.mp3"))
        job["files"] = files
        job["state"] = "done" if files else "error"
        job["message"] = "Done" if files else "No MP3 produced"
        job["progress"] = 100
    except Exception as e:  # noqa: BLE001
        job["state"], job["message"] = "error", str(e)


@app.post("/api/download")
def download():
    data = request.get_json(silent=True) or {}
    url = (data.get("url") or "").strip()
    quality = str(data.get("quality", "192"))
    if not url.startswith(("http://", "https://")) or quality not in {"128", "192", "256", "320"}:
        return jsonify(error="Invalid link or quality"), 400
    job_id = uuid.uuid4().hex[:10]
    jobs[job_id] = {"state": "running", "progress": 0, "message": "Downloading…", "files": []}
    threading.Thread(target=run_job, args=(job_id, url, quality), daemon=True).start()
    return jsonify(id=job_id)


@app.get("/api/status/<job_id>")
def status(job_id):
    job = jobs.get(job_id)
    return (jsonify(job), 200) if job else (jsonify(error="unknown job"), 404)


@app.get("/files/<job_id>/<path:name>")
def get_file(job_id, name):
    if job_id not in jobs:
        return "Not found", 404
    return send_from_directory(OUT_DIR / job_id, name, as_attachment=True)


@app.get("/")
def index():
    return app.send_static_file("index.html")


if __name__ == "__main__":
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        ip = s.getsockname()[0]
    except OSError:
        ip = "localhost"
    print(f"\nOpen on your iPhone: http://{ip}:8000\n")
    app.run(host="0.0.0.0", port=8000, threaded=True)
