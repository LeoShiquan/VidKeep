"""Check a packaged app using synthetic metadata. No website or account required."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import argparse

parser = argparse.ArgumentParser()
parser.add_argument("app", type=Path)
parser.add_argument("--standalone", action="store_true", help="Require a self-contained app")
args = parser.parse_args()
app = args.app.resolve()
contents = app / "Contents"
resources = contents / "Resources"
info = plistlib.loads((contents / "Info.plist").read_bytes())
helper = contents / "Helpers" / "IQiyiPublicMetadata"
plugins = resources / "plugins"
tools = resources / "bin"
standalone = args.standalone or tools.is_dir()

for file in (contents / "MacOS" / info["CFBundleExecutable"], helper):
    if not os.access(file, os.X_OK):
        sys.exit(f"Missing executable: {file}")
    if b"/Users/" in file.read_bytes():
        sys.exit(f"Local user path in packaged executable: {file.name}")
for file in ("AppIcon.icns", "LICENSE", "THIRD_PARTY.md"):
    if not (resources / file).is_file():
        sys.exit(f"Missing resource: {file}")
result = subprocess.check_output([helper, "https://example.org/invalid"], timeout=5)
if json.loads(result) != {"error": "unavailable"}:
    sys.exit("Helper did not reject an unrelated host")

with tempfile.TemporaryDirectory() as directory:
    env = {**os.environ, "PYTHONDONTWRITEBYTECODE": "1"}
    ytdlp = "yt-dlp"
    if standalone:
        env = {"HOME": directory, "TMPDIR": directory, "PATH": f"{tools}:/usr/bin:/bin",
               "LANG": "en_US.UTF-8", "PYTHONDONTWRITEBYTECODE": "1", "DENO_NO_UPDATE_CHECK": "1"}
        ytdlp = tools / "yt-dlp"
        for name in ("yt-dlp", "ffmpeg", "ffprobe", "deno"):
            executable = tools / name
            if not executable.is_file() or not os.access(executable, os.X_OK) or executable.is_symlink():
                sys.exit(f"Missing standalone executable: {name}")
            subprocess.run(["codesign", "--verify", "--strict", executable], check=True)
            links = subprocess.check_output(["otool", "-L", executable], text=True)
            for line in links.splitlines():
                if "compatibility version" in line and not line.strip().startswith(("/usr/lib/", "/System/Library/")):
                    sys.exit(f"Unexpected external dependency: {line}")
            flag = "-version" if name.startswith("ff") else "--version"
            version = subprocess.check_output([executable, flag], env=env, text=True, timeout=45)
            print(name, version.splitlines()[0])
        for notice in ("yt-dlp-third-party.txt", "Deno-LICENSE.md", "ffmpeg-9.1-COPYING.GPLv2"):
            if not (resources / "ThirdParty" / notice).is_file():
                sys.exit(f"Missing third-party notice: {notice}")
    fixture = Path(directory) / "example.json"
    fixture.write_text(json.dumps({
        "id": "local", "title": "Example", "url": "https://video.example.org/clip.mp4",
        "ext": "mp4", "extractor": "fixture", "extractor_key": "Fixture", "duration": 3,
    }), encoding="utf-8")
    check = subprocess.run([
        ytdlp, "--ignore-config", "--no-plugin-dirs", "--plugin-dirs", plugins,
        "--no-cache-dir", "--no-update", "--simulate", "--verbose", "--load-info-json", fixture,
    ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30, check=True,
        env=env)
    # The full debug output may contain local paths or proxy settings. Don't publish it.
    for name in ("CunpianPublicVideo", "CunpianShareMetadata"):
        if name not in check.stdout:
            sys.exit(f"Plugin not detected by yt-dlp: {name}")
    if standalone and ("deno-" not in check.stdout or "yt_dlp_ejs" not in check.stdout):
        sys.exit("Could not detect bundled Deno and yt-dlp EJS support")

subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
print("Bundle, helper, yt-dlp plugins and code signature verified.")
