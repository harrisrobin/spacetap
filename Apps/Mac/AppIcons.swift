import AppKit
import CryptoKit
import Foundation
import SpaceTapCore

/// Names an app's current icon without revealing where the app lives. The key
/// changes when the bundle's Info.plist, its declared icon file, its asset
/// catalog or a custom icon set on the bundle changes.
nonisolated enum AppIconKey {
    /// Nil when the app declares no icon of its own, so the iPad shows its
    /// initial rather than a generic app icon.
    static func key(forBundleAt bundleURL: URL) -> String? {
        let bundle = bundleURL.standardizedFileURL
        let infoPlist = [bundle.appending(path: "Contents/Info.plist"), bundle.appending(path: "Info.plist")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
        let info = infoPlist.flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
        // Finder keeps a custom icon in a file named "Icon\r" inside the bundle.
        let customIcon = bundle.appending(path: "Icon\r")
        let hasCustomIcon = FileManager.default.fileExists(atPath: customIcon.path)
        let declaredFile = info["CFBundleIconFile"] as? String
        let declaresIcon = declaredFile?.isEmpty == false
            || (info["CFBundleIconName"] as? String)?.isEmpty == false
            || info["CFBundleIcons"] != nil
        guard declaresIcon || hasCustomIcon else { return nil }

        let resources = bundle.appending(path: "Contents/Resources")
        var iconFiles = [customIcon, resources.appending(path: "Assets.car")]
        if let declaredFile {
            iconFiles.append(resources.appending(path: declaredFile))
            if (declaredFile as NSString).pathExtension.isEmpty {
                iconFiles.append(resources.appending(path: declaredFile + ".icns"))
            }
        }
        let stamps = ([infoPlist] + iconFiles.map(Optional.some)).map { file in
            file.flatMap { modificationDate(of: $0) }.map { String($0.timeIntervalSince1970) } ?? "-"
        }
        let identity = ([bundle.path] + stamps).joined(separator: "\n")
        let digest = Data(SHA256.hash(data: Data(identity.utf8)).prefix(16))
        return "icon-v2-" + digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func modificationDate(of file: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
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
