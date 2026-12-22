import CryptoKit
import Foundation

/// The parts already made, one folder per spoken text and voice.
nonisolated struct SpeechCache: Sendable {
  static let maximumAge: TimeInterval = 7 * 24 * 3600
  static let maximumSize = 200 << 20

  let directory: URL
  /// Everything besides the text that changes the sound.
  let voice: String

  static var defaultDirectory: URL {
    URL.cachesDirectory.appending(
      path: "\(Bundle.main.bundleIdentifier ?? "app.supabit.supacode")/speech", directoryHint: .isDirectory)
  }

  /// The folder of a text, made when it is missing. Only the owner can read it.
  func folder(for script: SpeechScript) throws -> URL {
    let digest = SHA256.hash(data: Data("\(voice)\n\(script.speed)\n\(script.text)".utf8))
    let folder = directory.appending(
      path: digest.map { String(format: "%02x", $0) }.joined(), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder
  }

  static func sound(_ index: Int, in folder: URL) -> URL { folder.appending(path: "\(index).m4a") }

  static func info(_ index: Int, in folder: URL) -> SpeechPartInfo? {
    guard FileManager.default.fileExists(atPath: sound(index, in: folder).path),
      let data = try? Data(contentsOf: folder.appending(path: "\(index).json"))
    else { return nil }
    return try? JSONDecoder().decode(SpeechPartInfo.self, from: data)
  }

  /// Marks the text as used now, so `trim` does not take it from a listener.
  static func touch(_ index: Int, in folder: URL) {
    try? FileManager.default.setAttributes(
      [.modificationDate: Date.now], ofItemAtPath: folder.appending(path: "\(index).json").path)
  }

  /// Written after the sound, so a part with its info is complete.
  static func save(_ info: SpeechPartInfo, _ index: Int, in folder: URL) throws {
    try JSONEncoder().encode(info).write(to: folder.appending(path: "\(index).json"), options: .atomic)
  }

  private struct Entry {
    let folder: URL
    let used: Date
    let size: Int
  }

  /// Removes texts not touched for `maximumAge`, then the oldest ones above `maximumSize`.
  func trim(now: Date = .now, maximumSize: Int = Self.maximumSize) {
    let files = FileManager.default
    let folders = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    var kept: [Entry] = []
    for folder in folders {
      let contents = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
      let attributes = contents.compactMap { try? files.attributesOfItem(atPath: $0.path) }
      let created = try? files.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date
      let used = attributes.compactMap { $0[.modificationDate] as? Date }.max() ?? created ?? .distantPast
      if now.timeIntervalSince(used) > Self.maximumAge {
        try? files.removeItem(at: folder)
      } else {
        kept.append(Entry(folder: folder, used: used, size: attributes.compactMap { $0[.size] as? Int }.reduce(0, +)))
      }
    }
    var size = kept.map(\.size).reduce(0, +)
    for entry in kept.sorted(by: { $0.used < $1.used }) where size > maximumSize {
      try? files.removeItem(at: entry.folder)
      size -= entry.size
    }
  }
}
