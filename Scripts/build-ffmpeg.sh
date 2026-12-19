#!/bin/bash
# Build only from the verified archives supplied by prepare-tools.py.
set -euo pipefail
inputs="$1"
prefix="$PWD/local"
jobs="${JOBS:-8}"
export PATH="$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export MACOSX_DEPLOYMENT_TARGET=13.0
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
export LC_ALL=C
export CC=clang CXX=clang++
mkdir -p "$prefix/bin"
for name in pkgconf-3.0.11.tar.xz v1.13.2.tar.gz dav1d-1.5.5.tar.bz2 \
    x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2 lame-4.1.tar.gz ffmpeg-9.1.tar.xz; do
    tar -xf "$inputs/$name"
done
unzip -q "$inputs/meson-1.7.2-py3-none-any.whl" -d meson
(
    cd pkgconf-3.0.11
    ./configure --disable-shared --enable-static --prefix="$prefix"
    make -j"$jobs"
    make install
    ln -sf pkgconf "$prefix/bin/pkg-config"
) >pkgconf.log 2>&1 &
pkg=$!
(
    cd ninja-1.13.2
    python3 configure.py --bootstrap
    cp ninja "$prefix/bin/"
) >ninja.log 2>&1 &
ninja=$!
(
    cd x264-*
    ./configure --prefix="$prefix" --enable-static --enable-pic --disable-cli --disable-opencl
    make -j"$jobs"
    make install
) >x264.log 2>&1 &
x264=$!
(
    cd lame-4.1
    ./configure --prefix="$prefix" --disable-shared --enable-static --disable-frontend --disable-decoder
    make -j"$jobs"
    make install
) >lame.log 2>&1 &
lame=$!
failed=0
for pid in "$pkg" "$ninja" "$x264" "$lame"; do wait "$pid" || failed=1; done
if [[ "$failed" != 0 ]]; then
    tail -n 16 pkgconf.log ninja.log x264.log lame.log >&2
    exit 1
fi

echo 'Building dav1d'
PYTHONPATH="$PWD/meson" python3 -m mesonbuild.mesonmain setup dav1d-build dav1d-1.5.5 \
    --prefix "$prefix" --libdir lib --default-library static --buildtype release \
    --wrap-mode=nodownload -Denable_tests=false -Denable_tools=false
PYTHONPATH="$PWD/meson" ninja -C dav1d-build -j"$jobs" install

echo 'Building FFmpeg and ffprobe'
cd ffmpeg-9.1
./configure --prefix="$prefix" --cc=clang --disable-autodetect --disable-doc \
    --disable-debug --disable-shared --enable-static --disable-ffplay --disable-avdevice \
    --enable-gpl --enable-libx264 --enable-libmp3lame --enable-libdav1d \
    --enable-zlib --enable-bzlib --enable-iconv --enable-securetransport \
    --enable-videotoolbox --enable-audiotoolbox --pkg-config-flags=--static \
    --extra-cflags="-I$prefix/include" --extra-ldflags="-L$prefix/lib"
make -j"$jobs" EXTRALIBS=-liconv ffmpeg ffprobe
cp ffmpeg ffprobe "$prefix/bin/"
