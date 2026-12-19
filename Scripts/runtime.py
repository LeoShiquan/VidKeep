"""Prepare standalone media tools without installing anything into the user's system."""
import hashlib
import json
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "Scripts"
LOCK = SCRIPTS / "tools.lock.json"
RECIPE = SCRIPTS / "build-ffmpeg.sh"
INPUTS = ROOT / ".build" / "bundle-input"
FILES = json.loads(LOCK.read_text(encoding="utf-8"))
YTDLP = "yt-dlp_macos.zip"
DENO = "deno-aarch64-apple-darwin.zip"
X264 = "x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55"


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def fetch():
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("预置工具的发行包需要在 Apple 芯片 Mac 上构建。")
    INPUTS.mkdir(parents=True, exist_ok=True)
    for name, entry in FILES.items():
        path = INPUTS / name
        if path.is_file() and digest(path) == entry["sha256"]:
            continue
        print(f"Downloading {name}", flush=True)
        with tempfile.NamedTemporaryFile(dir=INPUTS) as tmp:
            subprocess.run(["/usr/bin/curl", "-q", "--proto", "=https", "-fLsS", "--retry", "3",
                            "--connect-timeout", "20", "--max-time", "600",
                            "-o", tmp.name, entry["url"]], check=True)
            if digest(Path(tmp.name)) != entry["sha256"]:
                raise SystemExit(f"SHA-256 mismatch: {name}")
            shutil.copyfile(tmp.name, path)


def build_media():
    key = hashlib.sha256(LOCK.read_bytes() + RECIPE.read_bytes() + platform.machine().encode()).hexdigest()
    cache = ROOT / ".build" / "media" / key
    stamp = cache / "checksums.json"
    if stamp.is_file():
        hashes = json.loads(stamp.read_text())
        if all((cache / name).is_file() and digest(cache / name) == hashes.get(name)
               for name in ("ffmpeg", "ffprobe")):
            return cache
    print("Building FFmpeg and ffprobe. See .build/media/build.log", flush=True)
    cache.mkdir(parents=True, exist_ok=True)
    # pkg-config and configure need a working path free of whitespace.
    with tempfile.TemporaryDirectory(prefix="vidkeep-ffmpeg-", dir="/private/tmp") as temp:
        with (cache.parent / "build.log").open("wb") as log:
            subprocess.run(["/bin/bash", RECIPE, INPUTS], cwd=temp,
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        hashes = {}
        for name in ("ffmpeg", "ffprobe"):
            target = cache / name
            shutil.copy(Path(temp) / "local/bin" / name, target)
            subprocess.run(["codesign", "--force", "--sign", "-", target], check=True)
            hashes[name] = digest(target)
        stamp.write_text(json.dumps(hashes))
    return cache


def install(resources):
    fetch()
    compiled = build_media()
    tools = resources / "bin"
    tools.mkdir()
    # The directory distribution keeps its private Python runtime next to the executable.
    for archive in (YTDLP, DENO):
        subprocess.run(["ditto", "-x", "-k", INPUTS / archive, tools], check=True)
    (tools / "yt-dlp_macos").rename(tools / "yt-dlp")
    for name in ("ffmpeg", "ffprobe"):
        shutil.copy(compiled / name, tools / name)
    for name in ("yt-dlp", "ffmpeg", "ffprobe", "deno"):
        subprocess.run(["codesign", "--verify", "--strict", tools / name], check=True)

    notices = resources / "ThirdParty"
    notices.mkdir()
    shutil.copyfile(INPUTS / "Deno-LICENSE.md", notices / "Deno-LICENSE.md")
    shutil.copyfile(tools / "_internal/THIRD_PARTY_LICENSES.txt", notices / "yt-dlp-third-party.txt")
    shutil.copyfile(LOCK, notices / LOCK.name)
    shutil.copyfile(RECIPE, notices / RECIPE.name)
    for archive, folder, files in [
        ("ffmpeg-9.1.tar.xz", "ffmpeg-9.1", ["LICENSE.md", "COPYING.GPLv2", "COPYING.LGPLv2.1"]),
        (X264 + ".tar.bz2", X264, ["COPYING"]),
        ("lame-4.1.tar.gz", "lame-4.1", ["COPYING", "LICENSE"]),
        ("dav1d-1.5.5.tar.bz2", "dav1d-1.5.5", ["COPYING"]),
        ("yt-dlp.tar.gz", "yt-dlp", ["LICENSE"]),
    ]:
        for filename in files:
            data = subprocess.check_output(["tar", "-xOf", INPUTS / archive, f"{folder}/{filename}"])
            (notices / f"{folder}-{filename}").write_bytes(data)


def sources(path):
    # Include the original upstream archives and the exact FFmpeg build recipe.
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_STORED) as archive:
        for name in FILES:
            if name not in (YTDLP, DENO):
                archive.write(INPUTS / name, "inputs/" + name)
        for item in (LOCK, RECIPE, SCRIPTS / "runtime.py", ROOT / "THIRD_PARTY.md"):
            archive.write(item, item.name)
        archive.writestr("README.txt",
            "VidKeep third-party sources. See THIRD_PARTY.md and tools.lock.json for upstream URLs.\n"
            "To rebuild FFmpeg on Apple silicon, from this directory run in a new folder:\n"
            'root="$PWD"\ncd "$(mktemp -d /private/tmp/vidkeep-rebuild.XXXXXXXX)"\n'
            'bash "$root/build-ffmpeg.sh" "$root/inputs"\n'
            "Outputs are local/bin/ffmpeg and local/bin/ffprobe.\n")


if __name__ == "__main__":
    fetch()
    print(build_media())
