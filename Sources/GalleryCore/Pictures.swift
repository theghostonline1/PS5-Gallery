// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import CJXR
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ShareFormat: String, CaseIterable, Codable, Sendable {
    case hdr, standard
    /// Clips under 10 MB, which is what Discord takes from everybody.
    case small
    /// The console's own file.
    case original
}

public enum Pictures {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)

    /// Decodes one of the console's JPEG XR files.
    public static func decodeJXR(_ data: Data) throws -> (image: CGImage, hdr: Bool) {
        var out = cjxr_image()
        let rc = data.withUnsafeBytes { cjxr_decode($0.baseAddress, $0.count, &out) }
        guard rc == 0, let px = out.pixels else { throw GalleryError.unreadable("the screenshot") }
        let hdr = out.bits == 16
        guard let provider = CGDataProvider(dataInfo: nil, data: px, size: out.length, releaseData: { _, p, _ in
            cjxr_free(UnsafeMutableRawPointer(mutating: p))
        }) else { cjxr_free(px); throw GalleryError.unreadable("the screenshot") }
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | (hdr ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard let img = CGImage(width: Int(out.width), height: Int(out.height), bitsPerComponent: Int(out.bits),
                                bitsPerPixel: Int(out.bits) * 4, bytesPerRow: out.stride,
                                space: hdr ? CGColorSpace(name: CGColorSpace.itur_2100_PQ)! : sRGB,
                                bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent) else { throw GalleryError.unreadable("the screenshot") }
        return (img, hdr)
    }

    /// The picture as the PS5 itself would show it in SDR.
    static func asSDR(_ hdr: CGImage, _ space: CGColorSpace) throws -> CGImage {
        guard let data = hdr.dataProvider?.data, let px = CFDataGetBytePtr(data) else { throw GalleryError.unreadable("the screenshot") }
        var out = Data(count: hdr.width * hdr.height * 4)
        out.withUnsafeMutableBytes { o in
            px.withMemoryRebound(to: UInt16.self, capacity: hdr.width * hdr.height * 4) {
                picture_sdr($0, UInt32(hdr.width), UInt32(hdr.height), Int32(space === p3 ? PICTURE_P3 : PICTURE_SRGB), o.bindMemory(to: UInt8.self).baseAddress!)
            }
        }
        guard let provider = CGDataProvider(data: out as CFData),
              let img = CGImage(width: hdr.width, height: hdr.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: hdr.width * 4, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent) else { throw GalleryError.unreadable("the screenshot") }
        return img
    }

    /// Writes a JPEG. In .hdr the file also carries a gain map, so it glows on an HDR screen and still looks right on any other.
    public static func writeJPEG(jxr data: Data, capture: Capture, format: ShareFormat, to url: URL) throws {
        let (cg, isHDR) = try decodeJXR(data)
        let stamp = exifStamp.string(from: capture.date)
        let props: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: stamp,
                                                       kCGImagePropertyExifDateTimeDigitized as String: stamp],
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFDateTime as String: stamp,
                                                       kCGImagePropertyTIFFImageDescription as String: capture.game],
        ]
        let space = isHDR && format == .hdr ? p3 : sRGB
        var opts: [CIImageRepresentationOption: Any] = [quality: format == .small ? 0.85 : 0.93]
        if isHDR && format == .hdr {
            // The console treats 250 nits as SDR white, macOS 203.
            opts[.hdrImage] = CIImage(cgImage: cg, options: [.expandToHDR: true]).applyingFilter("CIExposureAdjust", parameters: ["inputEV": log2(203.0 / 250)])
        }
        do {
            let base = CIImage(cgImage: isHDR ? try asSDR(cg, space) : cg).settingProperties(props)
            try context.writeJPEGRepresentation(of: base, to: url, colorSpace: space, options: opts)
        } catch let e as GalleryError { throw e } catch { throw GalleryError.unreadable("the screenshot") }
    }

    /// A small JPEG for the grid, from either of the console's thumbnail formats.
    public static func smallJPEG(from data: Data, width: CGFloat = 600) throws -> Data {
        var small: CGImage?
        if data.starts(with: [0x49, 0x49, 0xBC]) {
            let (cg, hdr) = try decodeJXR(data)
            let full = CIImage(cgImage: hdr ? try asSDR(cg, sRGB) : cg), k = min(1, width / full.extent.width)
            let scaled = full.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
            small = context.createCGImage(scaled, from: scaled.extent.integral, format: .RGBA8, colorSpace: sRGB)
        } else if let src = CGImageSourceCreateWithData(data as CFData, nil) {
            small = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                 kCGImageSourceThumbnailMaxPixelSize: Int(width)] as CFDictionary)
        }
        let out = NSMutableData()
        guard let small, let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GalleryError.unreadable("the thumbnail")
        }
        CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw GalleryError.unreadable("the thumbnail") }
        return out as Data
    }

    /// The console's curve and colours as a table for the video converter: what `picture_sdr` does, for clips.
    static let lookupTable: Data = {
        let to709: [[Float]] = [[1.660491, -0.587641, -0.07285], [-0.12455, 1.1329, -0.008349], [-0.018151, -0.100579, 1.11873]]
        let linear = (0...64).map { i -> Float in
            let v = picture_curve(Float(i) / 64)
            return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
        }
        func code(_ l: Float) -> Int { Int((l <= 0 ? 0 : l >= 1 ? 1 : l <= 0.0031308 ? l * 12.92 : 1.055 * powf(l, 1 / 2.4) - 0.055) * 1_000_000 + 0.5) }
        var out = Data("LUT_3D_SIZE 65\n".utf8)
        out.reserveCapacity(65 * 65 * 65 * 27)
        for b in linear { for g in linear { for r in linear {
            for (i, m) in to709.enumerated() {
                var n = code(m[0] * r + m[1] * g + m[2] * b), digits = [UInt8](repeating: 48, count: 6)
                let whole = n / 1_000_000
                n %= 1_000_000
                for k in (0..<6).reversed() { digits[k] = 48 + UInt8(n % 10); n /= 10 }
                out.append(contentsOf: [48 + UInt8(whole), 46] + digits + [i == 2 ? 10 : 32])
            }
        } } }
        return out
    }()

    static let exifStamp = Capture.formatter("yyyy:MM:dd HH:mm:ss")
}
