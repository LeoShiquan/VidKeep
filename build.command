#!/usr/bin/env python3
"""Build an ad-hoc signed, single-architecture VidKeep.app from this checkout."""
import argparse
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import tempfile
from Scripts import runtime

ROOT = Path(__file__).resolve().parent
RESOURCES = ROOT / "Resources"
APP = "VidKeep.app"
HELPER = "IQiyiPublicMetadata"


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def bundle(target, binaries, standalone):
    contents = target / "Contents"
    resources = contents / "Resources"
    for directory in ("MacOS", "Helpers", "Resources"):
        (contents / directory).mkdir(parents=True)
    shutil.copyfile(RESOURCES / "Info.plist", contents / "Info.plist")
    run("plutil", "-lint", contents / "Info.plist")
    shutil.copyfile(RESOURCES / "AppIcon.icns", resources / "AppIcon.icns")
    for name in ("LICENSE", "THIRD_PARTY.md"):
        shutil.copyfile(ROOT / name, resources / name)
    # Allow only the project's Python sources, never local caches or test fixtures.
    for plugin in (RESOURCES / "plugins").rglob("*.py"):
        destination = resources / plugin.relative_to(RESOURCES)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(plugin, destination)
    helper = contents / "Helpers" / HELPER
    # Swift release builds can retain absolute source paths in the debug map.
    # Strip only the staged copies, before signing them.
    for executable in (contents / "MacOS" / "VidKeep", helper):
        shutil.copy(binaries / executable.name, executable)
        run("xcrun", "strip", "-S", executable)
    run("codesign", "--force", "--sign", "-", helper)
    if standalone:
        runtime.install(resources)
    run("codesign", "--force", "--sign", "-", target)
    run("codesign", "--verify", "--deep", "--strict", target)


def checksum(path):
    path.with_suffix(".zip.sha256").write_text(f"{runtime.digest(path)}  {path.name}\n", encoding="utf-8")


def archive(app):
    info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    stem = f"VidKeep-{version}-{build}"
    path = dist / f"{stem}-macOS-{platform.machine()}-Full.zip"
    sources = dist / f"{stem}-ThirdPartySources.zip"
    with tempfile.TemporaryDirectory(dir=dist) as work:
        stage = Path(work)
        run("ditto", "-c", "-k", "--norsrc", "--keepParent", app, stage / path.name)
        runtime.sources(stage / sources.name)
        for output in (sources, path):
            (stage / output.name).replace(output)
            checksum(output)
    print(f"完整应用包  {path}\n配套组件源码  {sources}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", nargs="?", type=Path, help="New output directory (defaults to build/)")
    parser.add_argument("--standalone", action="store_true", help="Bundle pinned media tools on Apple silicon")
    parser.add_argument("--zip", action="store_true", help="Build standalone app and dependency source ZIPs under dist/")
    args = parser.parse_args()
    out = (args.destination or ROOT / "build").resolve()
    app = out / APP
    marker = out / ".vidkeep-build"
    # Custom output directories are write-once. Never replace an installed copy.
    if app.is_symlink() or (app.exists() and (args.destination or not marker.is_file())):
        parser.error(f"{app} 已存在，不能覆盖。请指定新的输出目录。")
    out.mkdir(parents=True, exist_ok=True)
    run("swift", "build", "-c", "release")
    binaries = Path(subprocess.check_output(
        ["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, text=True
    ).strip())
    with tempfile.TemporaryDirectory(prefix=".vidkeep-", dir=out) as temp:
        pending = Path(temp) / APP
        bundle(pending, binaries, args.standalone or args.zip)
        previous = Path(temp) / "previous.app"
        if app.exists():
            app.rename(previous)
        try:
            pending.rename(app)
        except OSError:
            if previous.exists():
                previous.rename(app)
            raise
    if not args.destination:
        marker.touch()
    print(f"已构建  {app}")
    if args.zip:
        archive(app)


if __name__ == "__main__":
    main()
