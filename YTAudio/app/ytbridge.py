"""Bridge between the Swift UI and yt-dlp. Runs inside the embedded interpreter."""
import json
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


def search(query, count=15):
    """Search YouTube and return a JSON string: [{id, title, channel, duration, url, thumb}]."""
    opts = {
        "quiet": True,
        "no_warnings": True,
        "extract_flat": True,
        "skip_download": True,
        "cachedir": False,
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info("ytsearch%d:%s" % (count, query), download=False)
    out = []
    for e in (info or {}).get("entries") or []:
        if not e or not e.get("id"):
            continue
        thumbs = e.get("thumbnails") or []
        out.append({
            "id": e["id"],
            "title": e.get("title") or "Untitled",
            "channel": e.get("channel") or e.get("uploader") or "",
            "duration": e.get("duration") or 0,
            "url": e.get("url") or "https://www.youtube.com/watch?v=" + e["id"],
            "thumb": (thumbs[0].get("url") if thumbs else "https://i.ytimg.com/vi/%s/mqdefault.jpg" % e["id"]),
        })
    return json.dumps(out)


MAX_PLAYLIST = 50


def download_playlist(url, out_dir, progress_cb):
    """Download every track of a playlist (up to MAX_PLAYLIST), one after another.

    Returns JSON: {"title": str, "files": [paths], "failed": [titles]}.
    A track that fails is skipped so the rest still download.
    """
    flat = {
        "quiet": True,
        "no_warnings": True,
        "extract_flat": "in_playlist",
        "skip_download": True,
        "cachedir": False,
        "playlistend": MAX_PLAYLIST,
    }
    with yt_dlp.YoutubeDL(flat) as ydl:
        info = ydl.extract_info(url, download=False)
    entries = [e for e in (info or {}).get("entries") or [] if e and e.get("id")][:MAX_PLAYLIST]
    if not entries:
        raise RuntimeError("No videos found in that playlist")

    # Keep each playlist's tracks together in their own folder.
    title = (info.get("title") or "Playlist").replace("/", "-").strip()[:80] or "Playlist"
    folder = os.path.join(out_dir, title)
    os.makedirs(folder, exist_ok=True)

    files, failed = [], []
    n = len(entries)
    for i, e in enumerate(entries):
        name = e.get("title") or e["id"]
        link = e.get("url") or "https://www.youtube.com/watch?v=" + e["id"]

        def cb(frac, msg, i=i, name=name):
            progress_cb((i + frac) / n, "Track %d/%d: %s" % (i + 1, n, name))

        progress_cb(i / n, "Track %d/%d: %s" % (i + 1, n, name))
        try:
            files.append(download(link, folder, cb))
        except Exception:
            failed.append(name)
    return json.dumps({"title": title, "files": files, "failed": failed})
