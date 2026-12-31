#!/usr/bin/env python3
"""
Simple desktop UI: paste a YouTube link, click Download, get an MP3.

Setup:
    pip install yt-dlp
    brew install ffmpeg        # or: sudo apt install ffmpeg / winget install ffmpeg

Run:
    python yt_mp3_ui.py

Only download content you own, that is in the public domain, or that is
licensed (e.g. Creative Commons) for download.
"""
import queue
import threading
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

from yt_dlp import YoutubeDL


class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("YouTube → MP3")
        self.geometry("560x340")
        self.minsize(480, 300)

        self.msgs = queue.Queue()
        self.out_dir = tk.StringVar(value=str(Path("~/Music/youtube").expanduser()))
        self.quality = tk.StringVar(value="192")

        pad = {"padx": 12, "pady": 6}

        ttk.Label(self, text="YouTube link (video or playlist):").pack(anchor="w", **pad)
        self.url_entry = ttk.Entry(self)
        self.url_entry.pack(fill="x", padx=12)
        self.url_entry.focus()
        self.url_entry.bind("<Return>", lambda e: self.start())

        row = ttk.Frame(self)
        row.pack(fill="x", **pad)
        ttk.Label(row, text="Save to:").pack(side="left")
        ttk.Entry(row, textvariable=self.out_dir).pack(side="left", fill="x", expand=True, padx=6)
        ttk.Button(row, text="Browse…", command=self.browse).pack(side="left")

        row2 = ttk.Frame(self)
        row2.pack(fill="x", padx=12)
        ttk.Label(row2, text="Quality (kbps):").pack(side="left")
        ttk.Combobox(
            row2, textvariable=self.quality, values=["128", "192", "256", "320"],
            width=6, state="readonly",
        ).pack(side="left", padx=6)
        self.btn = ttk.Button(row2, text="Download MP3", command=self.start)
        self.btn.pack(side="right")

        self.bar = ttk.Progressbar(self, mode="determinate", maximum=100)
        self.bar.pack(fill="x", **pad)

        self.status = tk.Text(self, height=8, state="disabled", wrap="word")
        self.status.pack(fill="both", expand=True, padx=12, pady=(0, 12))

        self.after(100, self.poll)

    # ---- UI helpers -------------------------------------------------
    def browse(self):
        d = filedialog.askdirectory(initialdir=self.out_dir.get())
        if d:
            self.out_dir.set(d)

    def log(self, text):
        self.status.config(state="normal")
        self.status.insert("end", text + "\n")
        self.status.see("end")
        self.status.config(state="disabled")

    def poll(self):
        try:
            while True:
                kind, value = self.msgs.get_nowait()
                if kind == "log":
                    self.log(value)
                elif kind == "progress":
                    self.bar["value"] = value
                elif kind == "done":
                    self.btn.config(state="normal")
                    self.bar["value"] = 100
        except queue.Empty:
            pass
        self.after(100, self.poll)

    # ---- Download ---------------------------------------------------
    def start(self):
        url = self.url_entry.get().strip()
        if not url.startswith(("http://", "https://")):
            messagebox.showwarning("Invalid link", "Please paste a valid YouTube URL.")
            return
        self.btn.config(state="disabled")
        self.bar["value"] = 0
        self.log(f"Starting: {url}")
        threading.Thread(target=self.worker, args=(url,), daemon=True).start()

    def hook(self, d):
        if d["status"] == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate")
            if total:
                self.msgs.put(("progress", d["downloaded_bytes"] / total * 100))
        elif d["status"] == "finished":
            self.msgs.put(("log", "Download finished, converting to MP3…"))

    def worker(self, url):
        out = Path(self.out_dir.get()).expanduser()
        try:
            out.mkdir(parents=True, exist_ok=True)
            opts = {
                "format": "bestaudio/best",
                "outtmpl": str(out / "%(playlist_title|)s" / "%(title)s.%(ext)s"),
                "postprocessors": [
                    {
                        "key": "FFmpegExtractAudio",
                        "preferredcodec": "mp3",
                        "preferredquality": self.quality.get(),
                    },
                    {"key": "FFmpegMetadata"},
                ],
                "progress_hooks": [self.hook],
                "ignoreerrors": True,
                "quiet": True,
                "no_warnings": True,
            }
            with YoutubeDL(opts) as ydl:
                ydl.download([url])
            self.msgs.put(("log", f"Done. Saved in: {out}"))
        except Exception as e:  # noqa: BLE001
            self.msgs.put(("log", f"Error: {e}"))
        finally:
            self.msgs.put(("done", None))


if __name__ == "__main__":
    App().mainloop()
