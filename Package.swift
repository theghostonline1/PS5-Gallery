// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PS5Gallery",
    platforms: [.macOS(.v15)],
    targets: [
        // jxrlib (BSD, Microsoft): macOS can't read JPEG XR, which is what the PS5 saves HDR screenshots as.
        .target(
            name: "CJXR",
            exclude: [
                "jxrlib/LICENSE",
                "jxrlib/image/decode/strdec_x86.c",
                "jxrlib/image/encode/strenc_x86.c",
            ],
            cSettings: [
                .define("__ANSI__"), .define("DISABLE_PERF_MEASUREMENT"),
                .headerSearchPath("jxrlib"), .headerSearchPath("jxrlib/common/include"),
                .headerSearchPath("jxrlib/image/sys"), .headerSearchPath("jxrlib/jxrgluelib"),
                .unsafeFlags(["-w", "-O2", "-fno-strict-aliasing",
                              "-Wno-error=implicit-function-declaration", "-Wno-error=int-conversion",
                              "-Wno-error=incompatible-function-pointer-types"]),
            ]
        ),
        .target(name: "GalleryCore", dependencies: ["CJXR"]),
        .executableTarget(name: "PS5Gallery", dependencies: ["GalleryCore"]),
        .testTarget(name: "GalleryCoreTests", dependencies: ["GalleryCore"]),
    ],
    swiftLanguageModes: [.v5]
)
