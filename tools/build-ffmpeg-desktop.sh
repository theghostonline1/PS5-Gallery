#!/bin/bash
# Builds the video converter for the Windows and Linux apps: FFmpeg with x264 and x265 and nothing else that isn't needed. GPL.
# Runs on Ubuntu. Windows needs: apt install g++-mingw-w64-x86-64-posix. Both need: build-essential cmake nasm curl xz-utils.
#   tools/build-ffmpeg-desktop.sh linux|windows OUT_FOLDER
set -euo pipefail
os=$1; mkdir -p "$2"; out=$(cd "$2" && pwd); work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
jobs=$(nproc)
get() {   # name, address, sha256
  curl -fsSL --retry 4 -o "$work/$1" "$2"
  echo "$3  $work/$1" | sha256sum -c --quiet
  mkdir "$work/${1%%.*}"; tar -xf "$work/$1" -C "$work/${1%%.*}" --strip-components 1
}
get ffmpeg.tar.xz https://ffmpeg.org/releases/ffmpeg-8.1.1.tar.xz b6863adde98898f42602017462871b5f6333e65aec803fdd7a6308639c52edf3
get x264.tar.gz https://github.com/mirror/x264/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.gz cd71a7515b0e9a012e1ac9b1f8415bebcaf6fc97d4db32286642ac4c0fbe24f9
get x265.tar.gz https://bitbucket.org/multicoreware/x265_git/downloads/x265_4.1.tar.gz a31699c6a89806b74b0151e5e6a7df65de4b49050482fe5ebf8a4379d7af8f29
cp "$work"/*.tar.* "$out/"                 # published next to the app, as the licence asks

pre=$work/pre; cross=(); cmake=(); target=(); link=-static-libgcc; cxx=-l:libstdc++.a      # on Linux only the system's own C library stays outside
export PKG_CONFIG_LIBDIR=$pre/lib/pkgconfig
if [ "$os" = windows ]; then
  h=x86_64-w64-mingw32; link=-static; cxx=-lstdc++
  cross=(--host=$h --cross-prefix=$h-)
  cmake=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER=$h-gcc-posix -DCMAKE_CXX_COMPILER=$h-g++-posix -DCMAKE_RC_COMPILER=$h-windres)
  target=(--arch=x86_64 --target-os=mingw32 --cross-prefix=$h- --cc=$h-gcc-posix --cxx=$h-g++-posix --pkg-config=pkg-config --enable-cross-compile)
fi
(cd "$work/x264" && ./configure "${cross[@]}" --prefix="$pre" --enable-static --enable-pic --disable-cli --disable-opencl --bit-depth=8 --chroma-format=420 >/dev/null && make -j"$jobs" >/dev/null && make install >/dev/null)
# HDR clips have ten bits, so that is the only kind x265 is built for.
(cmake -S "$work/x265/source" -B "$work/x265/b" "${cmake[@]}" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$pre" -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DHIGH_BIT_DEPTH=ON -DENABLE_LIBNUMA=OFF -DENABLE_PIC=ON >/dev/null \
  && cmake --build "$work/x265/b" -j"$jobs" >/dev/null && cmake --install "$work/x265/b" >/dev/null)
sed -i "s/-lgcc_s//g; s/-lstdc++/$cxx/g" "$pre/lib/pkgconfig/x265.pc"
cd "$work/ffmpeg"
./configure "${target[@]}" --prefix="$pre" --pkg-config-flags=--static --extra-cflags="-I$pre/include" --extra-ldflags="-L$pre/lib $link" --extra-libs="$cxx -lm" \
  --enable-gpl --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug --disable-ffplay --disable-ffprobe --disable-avdevice \
  --enable-libx264 --enable-libx265 --enable-protocol=file,pipe --enable-demuxer=matroska,mov --enable-muxer=mp4,null \
  --enable-decoder=vp9,opus,h264,aac --enable-parser=vp9,opus,h264,aac --enable-encoder=libx264,libx265,aac,wrapped_avframe \
  --enable-filter=setparams,crop,scale,format,lut3d,fps,null,anull,aresample,aformat --enable-bsf=aac_adtstoasc,vp9_superframe_split,extract_extradata
make -j"$jobs" >/dev/null
e=; [ "$os" = windows ] && e=.exe
${cross:+x86_64-w64-mingw32-}strip "ffmpeg$e"
cp "ffmpeg$e" "$out/"
ls -l "$out"
[ "$os" = windows ] || [ "$(objdump -p "$out/ffmpeg" | grep NEEDED | grep -vcE "lib(c|m|mvec)\.so|ld-linux")" = 0 ]
