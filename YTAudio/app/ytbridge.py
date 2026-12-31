"""Bridge between the Swift UI and yt-dlp. Runs inside the embedded interpreter."""
import os
import certifi

os.environ["SSL_CERT_FILE"] = certifi.where()

import yt_dlp


def download(url, out_dir, progress_cb):
    """Download best native m4a audio into out_dir. Returns the file path.

    progress_cb(fraction, message) is called as the download proceeds.
    """
    def hook(d):
        if d.get("status") == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
            if total:
                progress_cb(d.get("downloaded_bytes", 0) / total, "Downloading…")
        elif d.get("status") == "finished":
            progress_cb(1.0, "Finishing…")

    opts = {
        "format": "bestaudio[ext=m4a]/bestaudio",
        "outtmpl": os.path.join(out_dir, "%(title).150B.%(ext)s"),
        "noplaylist": True,
        "quiet": True,
        "no_warnings": True,
        "progress_hooks": [hook],
        "cachedir": False,
        "restrictfilenames": False,
        "windowsfilenames": True,
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True)
        return ydl.prepare_filename(info)
