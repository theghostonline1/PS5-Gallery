#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# desktop/native/build-wasm.sh : makes desktop/src/core/pictures.wasm from pictures.c and the JPEG XR decoder.
# Needs clang and wasm-ld, and from https://github.com/WebAssembly/wasi-sdk/releases the wasi-sysroot and libclang_rt archives:
#   SYSROOT = the unpacked wasi-sysroot, RT = the unpacked libclang_rt.builtins*.a for wasm32
set -euo pipefail
cd "$(dirname "$0")"
J=../../Sources/CJXR; CLANG=${CLANG:-clang}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=(--target=wasm32-wasip1 --sysroot="$SYSROOT" -O3 -msimd128 -fno-strict-aliasing -w -D__ANSI__ -DDISABLE_PERF_MEASUREMENT
   -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=incompatible-function-pointer-types
   -I$J/include -I$J/jxrlib -I$J/jxrlib/common/include -I$J/jxrlib/image/sys -I$J/jxrlib/jxrgluelib)
n=0; for f in pictures.c $J/cjxr.c $J/picture.c $(find $J/jxrlib -name '*.c' ! -name '*_x86.c' ! -name JXRTranscode.c | sort); do
  n=$((n + 1)); "$CLANG" "${F[@]}" -c "$f" -o "$T/$n.o" &
done; wait
"$CLANG" --target=wasm32-wasip1 --sysroot="$SYSROOT" -mexec-model=reactor -nodefaultlibs -O3 "$T"/*.o -lc -lm "$RT" -o ../src/core/pictures.wasm \
  -Wl,--no-entry -Wl,--strip-all -Wl,--gc-sections -Wl,-z,stack-size=1048576 -Wl,--max-memory=1073741824
ls -l ../src/core/pictures.wasm
