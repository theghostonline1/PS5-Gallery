#!/bin/bash
# Builds the Mac app's video converter: a small FFmpeg (LGPL, no GPL parts) for Apple silicon and Intel. Needs nasm.
#   tools/build-ffmpeg.sh ffmpeg-8.1.1.tar.xz        makes Helpers/ffmpeg
set -euo pipefail
source=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); cd "$(dirname "$0")/.."; mkdir -p Helpers; out=$PWD/Helpers/ffmpeg
echo "b6863adde98898f42602017462871b5f6333e65aec803fdd7a6308639c52edf3  $source" | shasum -a 256 -c --quiet
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
one() {
  mkdir "$work/$1"; tar -xf "$source" -C "$work/$1" --strip-components 1; cd "$work/$1"
  cross=(); [ "$1" = "$(uname -m)" ] || cross=(--enable-cross-compile --target-os=darwin)
  ./configure ${cross[@]+"${cross[@]}"} --cc="clang -arch $1" --arch="$1" --extra-cflags="-mmacosx-version-min=14.0" --extra-ldflags="-mmacosx-version-min=14.0" \
    --disable-everything --disable-autodetect --disable-doc --disable-ffplay --disable-ffprobe --disable-network --disable-avdevice --disable-debug \
    --enable-videotoolbox --enable-audiotoolbox \
    --enable-protocol=file,pipe,fd,tee --enable-demuxer=matroska,mov,aac --enable-muxer=tee,mp4,mov,null,hls \
    --enable-decoder=vp9,opus,h264,hevc,aac --enable-parser=vp9,opus,h264,hevc,aac \
    --enable-encoder=hevc_videotoolbox,h264_videotoolbox,aac,wrapped_avframe \
    --enable-hwaccel=vp9_videotoolbox,h264_videotoolbox,hevc_videotoolbox \
    --enable-bsf=vp9_superframe,vp9_superframe_split,hevc_mp4toannexb,h264_mp4toannexb,aac_adtstoasc,extract_extradata,hevc_metadata,h264_metadata \
    --enable-filter=setparams,crop,scale,format,lut3d,fps,aresample,null,anull,aformat >conf.log 2>&1 || { tail -20 conf.log; exit 1; }
  make -j3 ffmpeg >make.log 2>&1 || { grep -m5 error make.log; exit 1; }
  strip -x ffmpeg
}
(one arm64) & a=$!; (one x86_64) & b=$!; wait $a; wait $b
lipo -create "$work/arm64/ffmpeg" "$work/x86_64/ffmpeg" -output "$out"
codesign --force --sign - "$out"; ls -l "$out"; lipo -archs "$out"
