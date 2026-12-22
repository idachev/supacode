import Foundation

/// The lines of a file from the last to the first, read in blocks, so the end of a large
/// transcript costs little.
nonisolated struct ReversedLines {
  private let handle: FileHandle
  private let blockSize: Int
  /// Bytes before this offset are not read yet.
  private var offset: UInt64
  /// Bytes read but not returned; ends where the next line ends.
  private var pending = Data()

  init(_ file: URL, blockSize: Int) throws {
    handle = try FileHandle(forReadingFrom: file)
    self.blockSize = blockSize
    offset = try handle.seekToEnd()
  }

  /// nil before the first line of the file.
  mutating func next() throws -> Data? {
    var searchEnd = pending.count
    while true {
      if let newline = pending.prefix(searchEnd).lastIndex(of: UInt8(ascii: "\n")) {
        let line = Data(pending[(newline + 1)...])
        pending = Data(pending[..<newline])
        if line.isEmpty {
          searchEnd = pending.count
          continue
        }
        return line
      }
      guard offset > 0 else {
        defer { pending = Data() }
        return pending.isEmpty ? nil : pending
      }
      let count = min(UInt64(blockSize), offset)
      offset -= count
      try handle.seek(toOffset: offset)
      guard let block = try handle.read(upToCount: Int(count)), block.count == Int(count) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      pending = block + pending
      searchEnd = block.count
    }
  }

  func close() {
    try? handle.close()
  }
}
