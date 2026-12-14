import AppKit
import SwiftUI

private struct DetailContent: View {
    let perf: PerfModelStat?
    let strict: Bool
    var body: some View {
        modelDetailRow(tokIn: 395000, tokOut: 7000, tokCR: 2300000, tokCW: 0, tokReason: 4000,
                       pin: 2, pout: 10, pcr: 0.1, hit: 86, tint: Theme.codex,
                       perf: perf, generationOnly: strict)
    }
    // PRODUCTION_FUNCTIONS
}

@main private struct DetailOverflowCheck {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let output = CommandLine.arguments.dropFirst().first
        let variants: [(String, PerfModelStat?, Bool)] = [
            ("generation", .init(tps: 41, ttft: 5.3, n: 3, en: 0, kn: 3, generation: .init(o: 410, g: 10, n: 2)), true),
            ("request", .init(tps: 41, ttft: 5.3, n: 3, en: 3, kn: 3), true),
            ("ttft-only", .init(tps: 41, ttft: 2.6, n: 3), true),
            ("generic", .init(tps: 41, ttft: 5.3, n: 3, en: 1), false),
        ]
        var failures: [String] = []
        for language in [AppLanguage.zh, .en] {
            L10n.forcedLanguage = language
            for font in [PanelFontSize.small, .large] {
                UserDefaults.standard.setVolatileDomain([PanelFontSize.defaultsKey: font.rawValue], forName: UserDefaults.argumentDomain)
                for width in [253.0, 273.0, 560.0] {
                    for (name, perf, strict) in variants {
                        let canvas = CGSize(width: 740, height: 330)
                        let root = DetailContent(perf: perf, strict: strict)
                            .frame(width: width, alignment: .leading).padding(16)
                            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
                            .background(Theme.bg).environment(\.colorScheme, .dark)
                        let host = NSHostingView(rootView: root)
                        let window = NSWindow(contentRect: CGRect(origin: .zero, size: canvas),
                                              styleMask: .borderless, backing: .buffered, defer: false)
                        window.contentView = host
                        host.layoutSubtreeIfNeeded()
                        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        var escaped = 0
                        let scale = Double(bitmap.pixelsWide) / canvas.width
                        let columns = bitmap.pixelsWide, lines = bitmap.pixelsHigh
                        var rgba = [UInt8](repeating: 0, count: columns * lines * 4)
                        rgba.withUnsafeMutableBytes { bytes in
                            let context = CGContext(data: bytes.baseAddress, width: columns, height: lines,
                                                    bitsPerComponent: 8, bytesPerRow: columns * 4,
                                                    space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
                            context.draw(bitmap.cgImage!, in: CGRect(x: 0, y: 0, width: columns, height: lines))
                        }
                        for y in 0..<lines {
                            for x in Int((16 + width + 2) * scale)..<columns {
                                let i = (y * columns + x) * 4
                                let red = Int(rgba[i]), green = Int(rgba[i + 1]), blue = Int(rgba[i + 2])
                                if blue - red > 43 && blue - green > 25 { escaped += 1 }
                            }
                        }
                        let key = "\(language.rawValue)-\(font.rawValue)-\(Int(width))-\(name)"
                        if let output, width == 253, name == "generation" {
                            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output + "/" + key + ".png"))
                        }
                        if escaped > 0 { failures.append("\(key): \(escaped) text pixels outside the model detail row") }
                        withExtendedLifetime(window) {}
                    }
                }
            }
        }
        if failures.isEmpty { print("model detail overflow checks passed (48 layouts)") }
        else { for line in failures { print("FAIL: " + line) }; exit(1) }
    }
}
