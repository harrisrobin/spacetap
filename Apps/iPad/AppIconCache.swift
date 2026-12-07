import Foundation
import UIKit

/// App icons the Mac sent, kept on disk by icon key so reopening the panel or
/// relaunching shows them at once. Revoked access or a changed Mac identity
/// empties it.
@MainActor
final class AppIconCache {
    private let directory: URL
    private var images: [String: UIImage] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "AppIcons", directoryHint: .isDirectory)
    }

    func image(for key: String) -> UIImage? {
        if let image = images[key] { return image }
        guard let file = file(for: key), let data = try? Data(contentsOf: file),
              let image = UIImage(data: data) else { return nil }
        images[key] = image
        return image
    }

    func contains(_ key: String) -> Bool { image(for: key) != nil }

    /// Keeps a PNG only if it decodes, under a key safe to use as a file name.
    @discardableResult
    func store(_ png: Data, for key: String) -> Bool {
        guard let file = file(for: key), let image = UIImage(data: png) else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? png.write(to: file, options: .atomic)) != nil else { return false }
        images[key] = image
        return true
    }

    func removeAll() {
        images.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func file(for key: String) -> URL? {
        // Keys come from the Mac; anything but a plain token never touches the disk.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !key.isEmpty, key.utf8.count <= 128,
              key.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return directory.appending(path: "\(key).png")
    }
}
