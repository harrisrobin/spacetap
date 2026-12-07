import AppKit
import CryptoKit
import Foundation
import SpaceTapCore

/// Names an app's current icon without revealing where the app lives. The key
/// changes when the app bundle is replaced or updated, which is when its icon
/// can change.
nonisolated enum AppIconKey {
    static func key(forBundleAt bundleURL: URL) -> String {
        let infoPlist = bundleURL.appending(path: "Contents/Info.plist")
        let modified = (try? FileManager.default.attributesOfItem(atPath: infoPlist.path)[.modificationDate] as? Date)
            .map { $0.timeIntervalSince1970 } ?? 0
        let identity = "\(bundleURL.standardizedFileURL.path)\n\(modified)"
        let digest = Data(SHA256.hash(data: Data(identity.utf8)).prefix(16))
        return "icon-v1-" + digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

nonisolated protocol AppIconRendering: Sendable {
    /// A PNG of the app's icon, `pixels` square.
    func png(forBundleAt bundleURL: URL, pixels: Int) async -> Data?
}

nonisolated struct WorkspaceAppIconRenderer: AppIconRendering {
    func png(forBundleAt bundleURL: URL, pixels: Int) async -> Data? {
        await MainActor.run {
            let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixels,
                pixelsHigh: pixels,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return nil }
            bitmap.size = NSSize(width: pixels, height: pixels)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.current?.flushGraphics()
            return bitmap.representation(using: .png, properties: [:])
        }
    }
}

nonisolated extension WorkspaceMap {
    /// Every icon key a tile in this map names.
    var iconKeys: Set<String> {
        Set(displays.flatMap(\.workspaces).flatMap(\.tiles).compactMap { $0.app?.iconKey })
    }
}
