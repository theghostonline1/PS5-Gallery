# Third-party notices

PS5 Gallery is GPL-3.0-or-later. It uses the work of others, under their own
licences. The full texts are in [`licenses/`](licenses).

| What | Where | Licence |
| --- | --- | --- |
| [jxrlib](https://github.com/4creators/jxrlib) 1.2, Copyright © Microsoft Corp. | Reads JPEG XR. `Sources/CJXR/jxrlib`, in every version of the app | BSD-2-Clause, `jxrlib-BSD.txt` |
| [stb_image_write](https://github.com/nothings/stb) 1.19 by Sean Barrett | Writes JPEGs in the Windows and Linux app. `desktop/native/stb_image_write.h` | Public domain or MIT, at the end of the file |
| [FFmpeg](https://ffmpeg.org) 8.1.1, Copyright © the FFmpeg developers | Converts clips. A separate program next to the app | Windows and Linux: GPL-2.0-or-later, `GPL-2.0.txt`. Mac: LGPL-2.1-or-later, `LGPL-2.1.txt` |
| [x264](https://www.videolan.org/developers/x264.html) commit b35605ac, Copyright © the x264 project | H.264 in the Windows and Linux converter | GPL-2.0-or-later, `GPL-2.0.txt` |
| [x265](https://bitbucket.org/multicoreware/x265_git) 4.1, Copyright © MulticoreWare, Inc | HEVC in the Windows and Linux converter | GPL-2.0-or-later, `GPL-2.0.txt` |
| [MinGW-w64](https://www.mingw-w64.org) runtime, Copyright © the mingw-w64 project | Inside the Windows converter | ZPL, MIT and others, `mingw-w64.txt` |
| [Electron](https://www.electronjs.org) 45.8.3, Copyright © Electron contributors and GitHub Inc. | The Windows and Linux app's window | MIT, `Electron-MIT.txt`. The parts it's made of are in `LICENSES.chromium.html` next to the app |
| [wasi-libc](https://github.com/WebAssembly/wasi-libc) and LLVM compiler-rt | The C library inside `pictures.wasm` | MIT, `wasi-libc-MIT.txt`, and Apache-2.0 with LLVM exceptions, `LLVM-Apache-2.0.txt` |

The converter is unmodified. Its source is attached to every release as
`converter-source.zip`, and `tools/build-ffmpeg-desktop.sh` and
`tools/build-ffmpeg.sh` are how it's built.
