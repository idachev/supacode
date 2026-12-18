import AppKit
import Foundation
import SupacodeSettingsShared

nonisolated private let imagePasteLogger = SupaLogger("RemoteAccess")

/// Why an `image.paste` was refused; `code` and `message` are what the phone
/// is told (the protocol's error table).
nonisolated enum RemoteImagePasteRejection: Error, Equatable, Sendable {
  case missingContent
  case notBase64
  case tooLarge
  case unknownFormat
  case notAttached
  case readOnly
  /// The agent runs on the ssh host and cannot read a file on this Mac.
  case sshWorktree
  case notSaved
  case inputFailed

  var code: String {
    switch self {
    case .missingContent, .notBase64, .tooLarge, .unknownFormat: "image_invalid"
    case .notAttached, .readOnly, .sshWorktree: "image_unavailable"
    case .notSaved, .inputFailed: "image_failed"
    }
  }

  var message: String {
    switch self {
    case .missingContent: "image.paste needs a contentId"
    case .notBase64: "image.paste needs base64 b64"
    case .tooLarge: "the image is larger than 2 MiB"
    case .unknownFormat: "the image must be PNG, JPEG, GIF or WebP"
    case .notAttached: "terminal not attached"
    case .readOnly: "this terminal is read-only"
    case .sshWorktree: "images cannot be pasted into an ssh worktree's terminal"
    case .notSaved: "the image could not be saved on the Mac"
    case .inputFailed: "terminal input failed"
    }
  }
}

/// The image formats the agents take, recognised by a file's first bytes; the
/// raw value is the file extension.
nonisolated enum RemoteImageFormat: String, Sendable {
  case png
  case jpeg = "jpg"
  case gif
  case webp

  init?(contentsOf image: Data) {
    let head = Array(image.prefix(12))
    if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
      self = .png
    } else if head.starts(with: [0xFF, 0xD8, 0xFF]) {
      self = .jpeg
    } else if head.starts(with: Array("GIF87a".utf8)) || head.starts(with: Array("GIF89a".utf8)) {
      self = .gif
    } else if head.starts(with: Array("RIFF".utf8)), head.dropFirst(8).elementsEqual("WEBP".utf8) {
      self = .webp
    } else {
      return nil
    }
  }
}

/// One checked image of an `image.paste`.
nonisolated struct RemotePastedImage: Equatable, Sendable {
  static let byteLimit = 2 * 1024 * 1024
  /// The base64 length of `byteLimit` bytes; a longer text is refused undecoded.
  static let base64Limit = (byteLimit + 2) / 3 * 4

  let data: Data
  let format: RemoteImageFormat

  init(base64: String?) throws(RemoteImagePasteRejection) {
    guard let base64 else { throw .notBase64 }
    guard base64.utf8.count <= Self.base64Limit else { throw .tooLarge }
    guard let data = Data(base64Encoded: base64) else { throw .notBase64 }
    guard data.count <= Self.byteLimit else { throw .tooLarge }
    guard let format = RemoteImageFormat(contentsOf: data) else { throw .unknownFormat }
    self.data = data
    self.format = format
  }
}

/// Where `image.paste` saves the images it pastes. Not under the config
/// directory: that one may be a link into a settings repository.
nonisolated struct RemoteImageStore: Sendable {
  /// How long an image stays; an agent may read it again later in its session.
  static let lifetime: TimeInterval = 7 * 24 * 60 * 60
  static let live = RemoteImageStore(
    directory: URL.cachesDirectory.appending(
      path: "app.supabit.supacode/remote-images", directoryHint: .isDirectory))

  let directory: URL
  var now: @Sendable () -> Date = { Date() }

  /// Writes the image under a new name, readable by the owner only.
  func save(_ image: RemotePastedImage) throws(RemoteImagePasteRejection) -> URL {
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      imagePasteLogger.error("image.paste directory failed, error: '\(error)'")
      throw .notSaved
    }
    let file = directory.appending(
      path: "\(UUID().uuidString).\(image.format.rawValue)", directoryHint: .notDirectory)
    let saved = FileManager.default.createFile(
      atPath: file.path(percentEncoded: false), contents: image.data, attributes: [.posixPermissions: 0o600])
    guard saved else {
      imagePasteLogger.error("image.paste file not written, bytes: \(image.data.count)")
      throw .notSaved
    }
    return file
  }

  func delete(_ file: URL) {
    do {
      try FileManager.default.removeItem(at: file)
    } catch {
      imagePasteLogger.warning("image.paste file not deleted, error: '\(error)'")
    }
  }

  /// Deletes the images older than `lifetime`; a folder, a link or a file this store did not name stays.
  func deleteExpired() {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
    let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
    let oldest = now().addingTimeInterval(-Self.lifetime)
    for file in files ?? [] where Self.isOwnName(file) {
      guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
        let modified = values.contentModificationDate, modified < oldest
      else { continue }
      delete(file)
    }
  }

  private static func isOwnName(_ file: URL) -> Bool {
    UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
      && RemoteImageFormat(rawValue: file.pathExtension) != nil
  }
}

/// Whether the program in a terminal turned bracketed paste on (DECSET 2004),
/// followed from the terminal's output. A sequence may be cut between chunks.
nonisolated struct BracketedPasteMode: Sendable {
  private enum Position {
    case text
    case afterEscape
    case controlSequence
    case privateMode(parameters: [UInt8])
  }

  private static let escape: UInt8 = 0x1B
  /// Longer parameters are no mode change a program sends; they are skipped.
  private static let parameterLimit = 64

  private(set) var isOn = false
  private var position = Position.text

  /// A snapshot sets every mode that is on, so what came before it does not count.
  mutating func follow(_ event: ZmxRemoteStream.Event) {
    switch event {
    case .snapshot(let bytes):
      self = Self()
      consume(bytes)
    case .output(let bytes):
      consume(bytes)
    case .sessionEnded, .closed:
      break
    }
  }

  mutating func consume(_ bytes: [UInt8]) {
    for byte in bytes {
      if case .text = position, byte != Self.escape { continue }
      position = next(after: byte)
    }
  }

  private mutating func next(after byte: UInt8) -> Position {
    switch (position, byte) {
    case (_, Self.escape):
      return .afterEscape
    case (.afterEscape, UInt8(ascii: "[")):
      return .controlSequence
    case (.afterEscape, UInt8(ascii: "c")):
      // A full reset turns every mode off.
      isOn = false
      return .text
    case (.controlSequence, UInt8(ascii: "?")):
      return .privateMode(parameters: [])
    case (.privateMode(let parameters), _):
      return next(after: byte, parameters: parameters)
    default:
      return .text
    }
  }

  /// Inside `ESC [ ?`: one more parameter byte, or the `h` / `l` that sets or resets the named modes.
  private mutating func next(after byte: UInt8, parameters: [UInt8]) -> Position {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: ";"):
      return parameters.count < Self.parameterLimit ? .privateMode(parameters: parameters + [byte]) : .text
    case UInt8(ascii: "h"), UInt8(ascii: "l"):
      let modes = parameters.split(separator: UInt8(ascii: ";"))
      if modes.contains(where: { $0.elementsEqual("2004".utf8) }) { isOn = byte == UInt8(ascii: "h") }
      return .text
    default:
      return .text
    }
  }
}

/// What an `image.paste` types into the terminal.
enum RemoteImagePasteInput {
  /// The file's path, escaped as a file dropped on the terminal is. Claude Code
  /// and Codex take a path as an image only when it arrives as a bracketed
  /// paste; a program that did not ask for one would show the markers as text.
  static func bytes(for file: URL, bracketed: Bool) -> [UInt8] {
    let path = NSPasteboard.ghosttyEscape(file.path(percentEncoded: false))
    return Array((bracketed ? "\u{1B}[200~\(path)\u{1B}[201~" : path).utf8)
  }
}
