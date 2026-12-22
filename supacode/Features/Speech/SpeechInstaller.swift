import CryptoKit
import Foundation

/// Where the voice lives on disk and how its process is started.
nonisolated struct SpeechInstallation: Sendable {
  struct ModelFile: Equatable, Sendable {
    let name: String
    let sha256: String
  }

  /// Grows with any change of the files below or of the lock file, so a new app installs its own voice.
  static let version = "bgmtts3-fast-0.2.0-1"
  static let source = URL(string: "https://huggingface.co/monydochev/bgmtts3-fast")
  static let revision = "d1e139655191155836dcff0b7070c0538a0cce2c"
  static let package = ModelFile(
    name: "bgmtts3_fast-0.2.0-py3-none-any.whl",
    sha256: "0426ca534665e61dacb89273a78bc2ac329a17a52a0de6be7bd53c409086ee29")
  static let files = [
    package,
    ModelFile(name: "text.q8.onnx", sha256: "e1b1597c7e5c7dc8714997986f54ca3e9fa1b2b8c925c320777a8cbbbcd02fc5"),
    ModelFile(name: "sound.q8.onnx", sha256: "8d46cbe972de16e656fe47c2040e491312543a26ad1943247d30c669e6361e49"),
    ModelFile(name: "stress_small.onnx", sha256: "608529df8a9050bb18e2c2ba586b0d5bc7aa095ad91cf0c470b20d3cfef6f5c8"),
  ]

  /// Holds every installed version and the Python they run on.
  let root: URL
  /// The app's folder with `speak.py` and `requirements.lock`.
  let resources: URL

  static var live: SpeechInstallation {
    SpeechInstallation(
      root: URL.applicationSupportDirectory.appending(path: "Supacode/speech", directoryHint: .isDirectory),
      resources: Bundle.main.bundleURL.appending(path: "Contents/Resources/speech", directoryHint: .isDirectory))
  }

  var directory: URL { root.appending(path: Self.version, directoryHint: .isDirectory) }
  var pythonDirectory: URL { root.appending(path: "python", directoryHint: .isDirectory) }
  var script: URL { resources.appending(path: "speak.py") }
  var requirements: URL { resources.appending(path: "requirements.lock") }

  /// The version folder is moved into place only after it spoke; the rest shows that nothing left it since.
  var isInstalled: Bool {
    FileManager.default.isExecutableFile(atPath: Self.python(in: directory).path)
      && Self.files.allSatisfy {
        FileManager.default.fileExists(atPath: Self.model(in: directory).appending(path: $0.name).path)
      }
  }

  static func python(in directory: URL) -> URL { directory.appending(path: "venv/bin/python") }
  static func model(in directory: URL) -> URL { directory.appending(path: "model", directoryHint: .isDirectory) }

  func launch(in directory: URL) -> SpeechHelper.Launch {
    SpeechHelper.Launch(
      executable: Self.python(in: directory),
      arguments: ["-I", script.path, Self.model(in: directory).path],
      directory: directory,
      // Nothing of the app's own environment: no keys, no worktree settings.
      environment: [
        "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
        "TMPDIR": FileManager.default.temporaryDirectory.path,
        "LANG": "en_US.UTF-8",
        "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
      ])
  }

  /// What the cache keys a sound by, besides its text.
  var voiceKey: String {
    let script = (try? Data(contentsOf: script)) ?? Data()
    return "\(Self.version) man " + SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
  }
}

/// Builds a `SpeechInstallation` in a temporary folder and moves it into place once it spoke.
nonisolated struct SpeechInstaller: Sendable {
  enum Step: Equatable, Sendable {
    case downloading(file: Int, count: Int)
    case buildingEnvironment
    case testing

    var title: String {
      switch self {
      case .downloading(let file, let count): "Downloading the voice, file \(file) of \(count)…"
      case .buildingEnvironment: "Preparing its Python environment…"
      case .testing: "Trying the voice…"
      }
    }
  }

  let installation: SpeechInstallation
  /// The first of these that exists is used.
  var uvCandidates: [URL] = Self.uvCandidates
  /// Downloads to a temporary file the caller owns.
  var download: @Sendable (URL) async throws -> URL = Self.download
  /// Runs a program to its end; throws with the end of its error output when it fails.
  var run: @Sendable (_ program: URL, _ arguments: [String], _ environment: [String: String]) async throws -> Void =
    Self.run
  /// Speaks a test sentence with the environment in the folder.
  var speak: @Sendable (SpeechHelper.Launch, SpeechHelper.Request) async throws -> Void = { launch, request in
    let helper = SpeechHelper(launch: launch)
    do {
      _ = try await helper.make(request)
      await helper.stop()
    } catch {
      await helper.stop()
      throw error
    }
  }

  private static let uvCandidates: [URL] =
    ["/opt/homebrew/bin/uv", "/usr/local/bin/uv"].map { URL(filePath: $0) }
    + [".local/bin/uv", ".cargo/bin/uv"].map { FileManager.default.homeDirectoryForCurrentUser.appending(path: $0) }

  @concurrent
  func install(progress: @Sendable (Step) async -> Void) async throws(SpeechError) {
    let files = FileManager.default
    guard let uvTool = uvCandidates.first(where: { files.isExecutableFile(atPath: $0.path) }) else {
      throw .unavailable("uv is missing on the Mac; install it with: brew install uv")
    }
    let building = installation.root.appending(path: "building-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: building) }
    do {
      try files.createDirectory(at: SpeechInstallation.model(in: building), withIntermediateDirectories: true)
      try await downloadModel(to: SpeechInstallation.model(in: building), progress: progress)
      await progress(.buildingEnvironment)
      try await buildEnvironment(in: building, with: uvTool)
      await progress(.testing)
      try await speak(
        installation.launch(in: building),
        SpeechHelper.Request(
          script: SpeechScript(text: "Гласът работи.", speed: 1), start: SpeechCursor(),
          seconds: SpeechSynthesizer.firstPartSeconds,
          output: building.appending(path: "test.m4a")))
      try? files.removeItem(at: building.appending(path: "test.m4a"))
      if files.fileExists(atPath: installation.directory.path) { try files.removeItem(at: installation.directory) }
      try files.moveItem(at: building, to: installation.directory)
    } catch let error as SpeechError {
      throw error
    } catch {
      throw .unavailable("the voice was not installed: \(error.localizedDescription)")
    }
    removeOtherVersions()
  }

  private func downloadModel(to folder: URL, progress: @Sendable (Step) async -> Void) async throws {
    guard let source = SpeechInstallation.source else { throw CocoaError(.fileNoSuchFile) }
    for (index, file) in SpeechInstallation.files.enumerated() {
      await progress(.downloading(file: index + 1, count: SpeechInstallation.files.count))
      let address = source.appending(path: "resolve/\(SpeechInstallation.revision)/\(file.name)")
      let downloaded = try await download(address)
      let digest = SHA256.hash(data: try Data(contentsOf: downloaded, options: .mappedIfSafe))
      guard digest.map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
        try? FileManager.default.removeItem(at: downloaded)
        throw SpeechError.unavailable("the downloaded file \(file.name) is not the expected one")
      }
      try FileManager.default.moveItem(at: downloaded, to: folder.appending(path: file.name))
    }
  }

  private func buildEnvironment(in folder: URL, with uvTool: URL) async throws {
    let environment = [
      "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin",
      "TMPDIR": FileManager.default.temporaryDirectory.path,
      // Its own Python: one that Homebrew upgrades away would break the voice later.
      "UV_PYTHON_INSTALL_DIR": installation.pythonDirectory.path,
    ]
    let python = SpeechInstallation.python(in: folder).path
    let package = SpeechInstallation.model(in: folder).appending(path: SpeechInstallation.package.name).path
    let install = ["pip", "install", "--no-config", "--python", python]
    try await run(
      uvTool, ["venv", "--no-config", "--managed-python", "--python", "3.12", folder.appending(path: "venv").path],
      environment)
    try await run(
      uvTool, install + ["--require-hashes", "--only-binary", ":all:", "-r", installation.requirements.path],
      environment)
    try await run(uvTool, install + ["--no-deps", "--offline", package], environment)
  }

  /// Older versions and builds an earlier run left behind.
  private func removeOtherVersions() {
    let kept = [installation.directory.lastPathComponent, installation.pythonDirectory.lastPathComponent]
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: installation.root.path)) ?? []
    for name in entries where !kept.contains(name) && (name.hasPrefix("bgmtts3-") || name.hasPrefix("building-")) {
      try? FileManager.default.removeItem(at: installation.root.appending(path: name))
    }
  }

  // MARK: - Live

  private static func download(_ address: URL) async throws -> URL {
    let (file, response) = try await URLSession.shared.download(from: address)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      try? FileManager.default.removeItem(at: file)
      throw SpeechError.unavailable("the voice could not be downloaded")
    }
    return file
  }

  private static func run(_ program: URL, _ arguments: [String], _ environment: [String: String]) async throws {
    let process = Process()
    process.executableURL = program
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    let log = FileManager.default.temporaryDirectory.appending(path: "speech-install-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: log.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    defer { try? FileManager.default.removeItem(at: log) }
    process.standardError = try FileHandle(forWritingTo: log)
    let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do { try process.run() } catch {
        process.terminationHandler = nil
        continuation.resume(throwing: error)
      }
    }
    guard status == 0 else {
      let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
      throw SpeechError.unavailable("uv failed: \(output.suffix(300).trimmingCharacters(in: .whitespacesAndNewlines))")
    }
  }
}
