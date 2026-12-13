import AppKit
import ImageIO

enum PEIconExtractor {
    /// The UI and the packager use the same representation, without passing NSImage across actors.
    static func imageData(executable: URL, customIcon: URL?) -> Data? {
        if let customIcon {
            guard let source = CGImageSourceCreateWithURL(customIcon as CFURL, nil) else { return nil }
            // ICNS often stores its smallest representation first.
            let indices = 0..<CGImageSourceGetCount(source)
            let largest = indices.max { pixelWidth(source, $0) < pixelWidth(source, $1) }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
            ]
            guard let largest,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, largest, options as CFDictionary)
            else { return nil }
            return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        return try? PEResources(executable).bestIcon()
    }

    private static func pixelWidth(_ source: CGImageSource, _ index: Int) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    }

    static func writeIcon(
        executable: URL, customIcon: URL?, fallback: Data,
        temporaryDirectory: URL, destination: URL,
        log: @escaping @Sendable (String) -> Void
    ) async throws {
        try Task.checkCancellation()
        let data = imageData(executable: executable, customIcon: customIcon)
        if data == nil {
            log("Unable to read icon; using default icon.")
        }
        let iconset = temporaryDirectory.appending(path: "AppIcon.iconset", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        try renderIconset(data ?? fallback, at: iconset)
        try await ProcessRunner.run(
            "/usr/bin/iconutil", arguments: ["-c", "icns", "-o", destination.path, iconset.path], log: log
        )
    }

    private static func renderIconset(_ data: Data, at directory: URL) throws {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
            throw BuildError.invalidInput("Unable to decode application icon.")
        }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                try Task.checkCancellation()
                let pixels = size * scale
                guard let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
                    throw BuildError.invalidInput("Unable to create icon bitmap.")
                }
                let side = CGFloat(pixels)
                let factor = side / max(image.size.width, image.size.height)
                let width = image.size.width * factor
                let height = image.size.height * factor
                let rect = NSRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.imageInterpolation = .high
                context.cgContext.clear(CGRect(x: 0, y: 0, width: side, height: side))
                image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw BuildError.invalidInput("Unable to encode PNG icon.")
                }
                let suffix = scale == 2 ? "@2x" : ""
                try png.write(to: directory.appending(path: "icon_\(size)x\(size)\(suffix).png"))
            }
        }
    }
}

private enum PEError: Error { case invalid }

private extension Data {
    func word(_ offset: Int) throws -> Int {
        guard offset >= 0, offset + 2 <= count else { throw PEError.invalid }
        return Int(self[offset]) | (Int(self[offset + 1]) << 8)
    }

    func dword(_ offset: Int) throws -> Int {
        try word(offset) | (word(offset + 2) << 16)
    }
}

private struct PEResources {
    private struct Section {
        let rva: Int
        let size: Int
        let fileOffset: Int
    }

    private let file: Data
    private let sections: [Section]
    private let root: Range<Int>

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let pe = try data.dword(0x3c)
        guard try data.word(0) == 0x5a4d, try data.dword(pe) == 0x4550 else { throw PEError.invalid }
        let count = try data.word(pe + 6)
        let optionalSize = try data.word(pe + 20)
        let optional = pe + 24
        let directories: Int
        switch try data.word(optional) {
        case 0x10b: directories = optional + 96  // PE32
        case 0x20b: directories = optional + 112 // PE32+
        default: throw PEError.invalid
        }
        let sectionTable = optional + optionalSize
        guard count <= 96, directories + 24 <= sectionTable, try data.dword(directories - 4) >= 3
        else { throw PEError.invalid }
        let sections = try (0..<count).map { index in
            let start = sectionTable + index * 40
            return try Section(rva: data.dword(start + 12), size: data.dword(start + 16),
                               fileOffset: data.dword(start + 20))
        }
        // Directory #2 gives the actual resource base, which can be partway into .rsrc.
        self.file = data
        self.sections = sections
        self.root = try Self.fileRange(data, sections: sections, descriptor: directories + 16)
    }

    private static func fileRange(_ data: Data, sections: [Section], descriptor: Int) throws -> Range<Int> {
        let rva = try data.dword(descriptor)
        let size = try data.dword(descriptor + 4)
        guard size > 0, let section = sections.first(where: {
            rva >= $0.rva && rva + size <= $0.rva + $0.size
        }) else { throw PEError.invalid }
        let offset = section.fileOffset + rva - section.rva
        guard offset + size <= data.count else { throw PEError.invalid }
        return offset..<(offset + size)
    }

    /// Directory offsets are relative to the resource base. Leaf data addresses are RVAs.
    private func directory(at offset: Int) throws -> [(id: Int, target: Int)] {
        let start = root.lowerBound + offset
        guard start + 16 <= root.upperBound else { throw PEError.invalid }
        let count = try file.word(start + 12) + file.word(start + 14)
        guard count <= 8192, start + 16 + count * 8 <= root.upperBound else { throw PEError.invalid }
        return try (0..<count).map { index in
            let entry = start + 16 + index * 8
            return try (file.dword(entry), file.dword(entry + 4))
        }
    }

    private func resources(type: Int) throws -> [(id: Int, bytes: Range<Int>)] {
        let subtree = 0x8000_0000
        guard let entry = try directory(at: 0).first(where: { $0.id == type && $0.target >= subtree })
        else { return [] }
        let names = try directory(at: entry.target - subtree)
        var result: [(Int, Range<Int>)] = []
        var budget = 16_384
        for name in names where name.target >= subtree {
            try Task.checkCancellation()
            guard let languages = try? directory(at: name.target - subtree) else { continue }
            budget -= languages.count
            guard budget >= 0 else { throw PEError.invalid }
            for language in languages where language.target < subtree {
                let leaf = root.lowerBound + language.target
                guard leaf + 16 <= root.upperBound,
                      let range = try? Self.fileRange(file, sections: sections, descriptor: leaf)
                else { continue }
                result.append((name.id, range))
                break
            }
        }
        return result
    }

    private struct Candidate {
        let pixels: Int
        let depth: Int
        let bytes: Range<Int>
    }

    func bestIcon() throws -> Data? {
        let icons = Dictionary(try resources(type: 3), uniquingKeysWith: { first, _ in first })
        var candidates: [Candidate] = []
        var budget = 16_384
        for (_, group) in try resources(type: 14) {
            let start = group.lowerBound
            guard group.count >= 6, try file.word(start) == 0, try file.word(start + 2) == 1 else { continue }
            let count = try file.word(start + 4)
            guard 6 + count * 14 <= group.count else { continue }
            budget -= count
            guard budget >= 0 else { throw PEError.invalid }
            for index in 0..<count {
                let entry = start + 6 + index * 14
                guard let bytes = icons[try file.word(entry + 12)], bytes.count <= 4 * 1024 * 1024 else { continue }
                let width = file[entry] == 0 ? 256 : Int(file[entry])
                let height = file[entry + 1] == 0 ? 256 : Int(file[entry + 1])
                candidates.append(Candidate(pixels: width * height, depth: try file.word(entry + 6), bytes: bytes))
            }
        }
        candidates.sort { ($0.pixels, $0.depth) > ($1.pixels, $1.depth) }
        var visited = Set<Range<Int>>()
        for candidate in candidates where visited.insert(candidate.bytes).inserted {
            try Task.checkCancellation()
            if let data = try? decode(candidate) { return data }
        }
        return nil
    }

    private func decode(_ candidate: Candidate) throws -> Data? {
        let raw = file.subdata(in: candidate.bytes)
        let isPNG = raw.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        if !isPNG && !raw.starts(with: [0x42, 0x4d]) {
            return try decodeDIB(raw)
        }
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...1024).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...1024).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Standard uncompressed Windows DIB. Its height includes the 1-bit AND mask.
    /// ImageIO's ICO decoder can discard that mask and the colors of zero-alpha icons.
    private func decodeDIB(_ data: Data) throws -> Data? {
        let header = try data.dword(0)
        guard [12, 40, 52, 56, 108, 124].contains(header), header <= data.count else { return nil }
        let core = header == 12
        let width = try core ? data.word(4) : data.dword(4)
        let rows = try core ? data.word(6) : Int(Int32(truncatingIfNeeded: data.dword(8)))
        let height = abs(rows) / 2
        let depth = try data.word(core ? 10 : 14)
        let compression = try core ? 0 : data.dword(16)
        guard (1...1024).contains(width), (1...1024).contains(height), rows.isMultiple(of: 2),
              [1, 4, 8, 16, 24, 32].contains(depth), compression == 0 else { return nil }
        let colors = try core ? 0 : data.dword(32)
        let paletteCount = colors == 0 && depth <= 8 ? 1 << depth : colors
        let paletteStride = core ? 3 : 4
        let pixels = header + paletteCount * paletteStride
        let rowSize = ((width * depth + 31) / 32) * 4
        let mask = pixels + height * rowSize
        let maskRowSize = ((width + 31) / 32) * 4
        guard mask <= data.count else { return nil }
        let hasMask = mask + height * maskRowSize <= data.count
        let hasAlpha = depth == 32 && stride(from: pixels + 3, to: mask, by: 4).contains { data[$0] != 0 }
        guard let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
            bytesPerRow: width * 4, bitsPerPixel: 32
        ), let rgba = image.bitmapData else { return nil }

        for y in 0..<height {
            let row = rows < 0 ? y : height - y - 1
            for x in 0..<width {
                let source = pixels + row * rowSize + x * depth / 8
                let output = (y * width + x) * 4
                if depth == 16 {
                    let value = try data.word(source) // BI_RGB, RGB555
                    rgba[output] = UInt8(((value >> 10) & 31) * 255 / 31)
                    rgba[output + 1] = UInt8(((value >> 5) & 31) * 255 / 31)
                    rgba[output + 2] = UInt8((value & 31) * 255 / 31)
                } else {
                    var bgr = source
                    if depth <= 8 {
                        let shift = 8 - depth - (x * depth % 8)
                        let index = (Int(data[source]) >> shift) & ((1 << depth) - 1)
                        guard index < paletteCount else { return nil }
                        bgr = header + index * paletteStride
                    }
                    rgba[output] = data[bgr + 2]
                    rgba[output + 1] = data[bgr + 1]
                    rgba[output + 2] = data[bgr]
                }
                if hasAlpha {
                    rgba[output + 3] = data[source + 3]
                } else {
                    let byte = mask + row * maskRowSize + x / 8
                    let transparent = hasMask && data[byte] & (0x80 >> (x % 8)) != 0
                    rgba[output + 3] = transparent ? 0 : 255
                }
            }
        }
        return image.representation(using: .png, properties: [:])
    }
}
