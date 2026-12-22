import Foundation

// The wire keys `t` (type) and `v` (version) are the protocol contract
// (docs/remote-access-protocol.md); Codable maps property names 1:1.
// swiftlint:disable identifier_name

/// Relay framing between Supacode and the Cloudflare relay: every text frame is
/// `<connId>\n<json>` (see `docs/remote-access-protocol.md`, "Relay framing").
nonisolated enum RemoteHostFrame {
  /// The connId that broadcasts a host frame to every phone.
  static let broadcastConnID = "*"
  /// The reserved connId of host → relay control frames (ИД3); never a phone's.
  static let controlConnID = "@"

  static func parse(_ text: String) -> (connID: String, json: Data)? {
    guard let newline = text.firstIndex(of: "\n"), newline != text.startIndex else { return nil }
    let connID = String(text[..<newline])
    let json = Data(text[text.index(after: newline)...].utf8)
    return (connID, json)
  }

  static func encode(connID: String, payload: Data) -> String {
    connID + "\n" + (String(bytes: payload, encoding: .utf8) ?? "{}")
  }

  /// `@\n{"t":"host.name","name":…}`: tells the relay this Mac's new name
  /// without a reconnect. The name is normalized (ИД4) and omitted when empty.
  static func renameFrame(name: String) -> String {
    let message = RemoteHostNameMessage(name: RemoteAccessConfig.normalizedHostName(name))
    return encode(connID: controlConnID, payload: RemoteJSON.encode(message))
  }
}

/// One message a phone sends. Every field except `t` is optional; each handler
/// checks the ones it needs.
nonisolated struct RemoteInboundMessage: Decodable, Equatable, Sendable {
  let t: String
  var id: Int?
  var v: Int?
  var contentId: String?
  var scrollback: Int?
  var b64: String?
  /// `tab.new`: the worktree to open the tab in; `worktree.delete`: the worktree to delete.
  var worktreeId: String?
  /// `tab.new`: the optional start size (`RemoteTabNewGrid.resolve`);
  /// `resize`: the requested size (`RemoteResizeRequest.resolve`).
  var cols: RemoteLenientInt?
  var rows: RemoteLenientInt?
  /// `conn.open` from the relay: the phone is on the Mac's network.
  var sameNetwork: Bool?
  /// `worktree.new`: the repository to create the worktree in (`repos[].id`); the sidebar edits
  /// (`RemoteSidebarEdit`): the repository to move or group.
  var repositoryId: RemoteLenientString?
  /// `worktree.new`: the branch name; `group.new`, `group.rename`: the group's name (required,
  /// trimmed by the host).
  var name: RemoteLenientString?
  /// Sidebar edits: the group to act on or to put a repository in (`sections[].groupId`).
  var groupId: RemoteLenientString?
  /// Sidebar edits: the row the moved one goes next to.
  var targetId: RemoteLenientString?
  /// `repository.move`: `before` or `after` the target.
  var position: RemoteLenientString?
  /// `attach`: `true` keeps the connection's other attachments; without it
  /// (or `false`) every other attachment of that connection is detached.
  var keep: Bool?
  /// `watch`: start (`true`, also when missing) or stop (`false`) the pushed `list`.
  var on: Bool?
  /// `resize`: the size is held with this connection as its owner: the Mac
  /// pane's layout changes do not change it, and it ends at the owner's
  /// `detach` of that content, its `attach` of another content without `keep`,
  /// a newer `resize` without `hold`, or 30 s after the owner's connection or
  /// stream was lost unless a held `resize` takes it over.
  var hold: Bool?
  /// `tab.close`: the tab to close.
  var tabId: String?
  /// `pane.split` / `pane.close`: the pane to act on.
  var paneId: String?
  /// `pane.split`: the split direction; a value of the wrong type decodes as invalid so the handler can answer it.
  var direction: RemoteLenientString?
  /// `speech.part` / `speech.stop`: the reading.
  var speechId: String?
  /// `speech.part`: which part of it, from 0.
  var index: Int?
}

/// An optional string field that never fails the message: a value that is not
/// a string decodes as an invalid value (`value == nil`), so the handler can
/// answer it instead of the whole request being dropped. An absent key (or
/// `null`) leaves the field itself nil.
nonisolated struct RemoteLenientString: Decodable, Equatable, Sendable {
  let value: String?

  init(_ value: String?) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    value = try? decoder.singleValueContainer().decode(String.self)
  }
}

/// An optional integer field that never fails the message: a value that is not
/// an integer (a string, a fraction, out of range) decodes as nil, so one bad
/// optional field cannot drop the whole request.
nonisolated struct RemoteLenientInt: Decodable, Equatable, Sendable {
  let value: Int?

  init(_ value: Int?) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    value = try? decoder.singleValueContainer().decode(Int.self)
  }
}

/// The grid a phone-opened tab starts at while the Mac does not show it.
nonisolated struct RemoteTabNewGrid: Equatable, Sendable {
  static let columnRange = 20...500
  static let rowRange = 5...200

  let columns: Int
  let rows: Int
  /// True when the phone asked for this size: the terminal takes it exactly,
  /// growing if needed. False for the default cap, which only shrinks.
  let exact: Bool

  /// The phone's `cols` × `rows`, clamped to `columnRange` × `rowRange`, when
  /// both are integers; otherwise the default cap `fallback`.
  static func resolve(cols: RemoteLenientInt?, rows: RemoteLenientInt?, fallback: (columns: Int, rows: Int)) -> Self {
    guard let columns = cols?.value, let rowCount = rows?.value else {
      return Self(columns: fallback.columns, rows: fallback.rows, exact: false)
    }
    return Self(
      columns: min(max(columns, columnRange.lowerBound), columnRange.upperBound),
      rows: min(max(rowCount, rowRange.lowerBound), rowRange.upperBound),
      exact: true)
  }

  /// The grid the new terminal starts at, so its PTY and zmx session are born
  /// at this size instead of being resized after.
  var startGrid: TerminalStartGrid {
    TerminalStartGrid(columns: columns, rows: rows, exact: exact)
  }
}

/// A client's `resize` of the terminal it is attached to, checked and clamped
/// to `RemoteTabNewGrid.columnRange` × `RemoteTabNewGrid.rowRange`.
nonisolated struct RemoteResizeRequest: Equatable, Sendable {
  let contentID: UUID
  let columns: Int
  let rows: Int
  /// `hold:true`: the requesting connection holds the size (`RemoteGridHolds`).
  var hold = false

  /// Why a `resize` is ignored (logged on the host; the client gets no reply).
  /// A valid request the host cannot apply is answered instead (`Failure`).
  nonisolated enum Ignored: Error, Equatable {
    case notAttached
    case invalidSize
  }

  /// The request, or why it is ignored: a content that is not one of the
  /// connection's `attached` contents, or `cols` / `rows` missing or not an integer.
  static func resolve(_ message: RemoteInboundMessage, attached: Set<UUID>) -> Result<Self, Ignored> {
    guard let raw = message.contentId, let contentID = UUID(uuidString: raw), attached.contains(contentID) else {
      return .failure(.notAttached)
    }
    guard let columns = message.cols?.value, let rows = message.rows?.value else {
      return .failure(.invalidSize)
    }
    let columnRange = RemoteTabNewGrid.columnRange
    let rowRange = RemoteTabNewGrid.rowRange
    return .success(
      Self(
        contentID: contentID,
        columns: min(max(columns, columnRange.lowerBound), columnRange.upperBound),
        rows: min(max(rows, rowRange.lowerBound), rowRange.upperBound),
        hold: message.hold == true))
  }
}

/// One try at applying a `resize` to a terminal (`RemoteSnapshotSource.resizeGrid`).
nonisolated enum RemoteResizeAttempt: Equatable, Sendable {
  /// The grid changes to the requested size; the PTY follows asynchronously.
  case applied
  /// The grid already has the requested size.
  case unchanged
  /// The surface exists but its cell metrics do not yet; try again.
  case notReady
  /// No live surface (never started since launch, or hibernated); wake it first.
  case noSurface
  /// No live surface, and the last start of the session failed.
  case failedToStart
}

/// How the app side of a valid `resize` ended: the grid changed, already had
/// that size, or the size cannot be applied (the requester gets an `error`
/// with `code` `resize_failed`). The reply then follows the session PTY
/// (`RemoteResizeConfirmation`).
nonisolated enum RemoteResizeResult: Equatable, Sendable {
  case applied
  case unchanged
  case failed(Failure)

  /// The `code` of the `error` a failed `resize` gets.
  static let errorCode = "resize_failed"

  nonisolated enum Failure: Error, Equatable, Sendable {
    /// No worktree lists the content any more.
    case contentGone
    /// The terminal had no live surface and could not be started.
    case wakeFailed
    /// The surface did not report cell metrics within `RemoteHostRouter.resizeReadyTimeout`.
    case notReady
    /// The app's grid changed but the session PTY kept another size.
    case sessionKeptItsSize
    /// The session PTY's size could not be read.
    case sizeUnreadable

    /// The `message` of the `error` frame.
    var message: String {
      switch self {
      case .contentGone: "the terminal is gone"
      case .wakeFailed: "the terminal did not start on the Mac"
      case .notReady: "the terminal was not ready on the Mac in time"
      case .sessionKeptItsSize: "the terminal session did not take the new size"
      case .sizeUnreadable: "could not read the terminal session's size"
      }
    }
  }
}

/// Whether the session PTY took a `resize`'s grid (`RemoteHostRouter.confirmResize`).
nonisolated enum RemoteResizeConfirmation: Equatable, Sendable {
  case matched
  /// The PTY has another size: the last one read.
  case mismatch(columns: Int, rows: Int)
  /// No read of the PTY size succeeded.
  case unreadable
}

/// The `resize` in flight per terminal, so a newer request of the same
/// terminal from any phone cancels an older one before it is applied (an older
/// wait's retry would otherwise put its size back over the newer one).
nonisolated struct RemoteResizeWaits {
  private struct Wait {
    let connID: String
    let token: UUID
    let task: Task<Void, Never>
  }

  private var byContent: [UUID: Wait] = [:]

  /// Records `task` as the wait for `contentID`, cancelling the one it replaces.
  mutating func start(contentID: UUID, connID: String, token: UUID, task: Task<Void, Never>) {
    cancel(contentID: contentID)
    byContent[contentID] = Wait(connID: connID, token: token, task: task)
  }

  /// Cancels the wait for `contentID`, whichever phone asked for it.
  mutating func cancel(contentID: UUID) {
    byContent.removeValue(forKey: contentID)?.task.cancel()
  }

  /// Cancels the waits `connID` asked for (it detached or left).
  mutating func cancel(connID: String) {
    for (contentID, wait) in byContent where wait.connID == connID {
      wait.task.cancel()
      byContent[contentID] = nil
    }
  }

  /// Cancels the wait for `contentID` only when `connID` asked for it (that
  /// phone detached from this terminal); another phone's wait stays.
  mutating func cancel(connID: String, contentID: UUID) {
    guard byContent[contentID]?.connID == connID else { return }
    cancel(contentID: contentID)
  }

  /// Forgets a finished wait, unless a newer one replaced it.
  mutating func finished(contentID: UUID, token: UUID) {
    guard byContent[contentID]?.token == token else { return }
    byContent[contentID] = nil
  }

  /// The phone whose wait for `contentID` is in flight.
  func pendingConnID(contentID: UUID) -> String? {
    byContent[contentID]?.connID
  }
}

// MARK: - Outbound payloads

/// The capability names a host announces in `hello.caps`.
nonisolated enum RemoteCapability {
  static let all = [
    "attach.keep", "watch", "layout", "tab.close", "pane.split", "pane.close", "resize.hold",
    "image.paste", "sidebar.edit", "speech",
  ]
}

nonisolated struct RemoteHelloMessage: Encodable, Equatable, Sendable {
  var t = "hello"
  var v = 1
  /// The host name (ИД4): the configured name or the computer name.
  let host: String
  /// This Mac's relay id (ИД1); omitted when it has none.
  var hostId: String?
  /// Where a phone on the Mac's network can try the LAN shortcut; omitted otherwise.
  var lan: RemoteLANCandidate?
  /// The app build the host runs, `Supacode <version> (<build>) · <build date> · <short git sha>`,
  /// the values About shows; each part only when known, nil when none is.
  var app: String?
  /// What this host can do, so a phone shows only the actions an older host would not drop. Always sent.
  var caps = RemoteCapability.all

  /// `Supacode 0.11.5 (154) · 2026-11-10 · 2e264f48`. Each part is added only when it is known: with
  /// one of version/build missing, what exists (`Supacode 0.11.5`); a missing date or sha is left out.
  /// `buildDate` is the stamped build clock (`2026-11-10 14:25:09`), cut to its day. nil when nothing
  /// is known, so an empty string or a trailing ` · ` is never sent.
  static func appLabel(
    shortVersion: String?,
    build: String?,
    buildDate: String? = nil,
    commit: String? = nil
  ) -> String? {
    let version = Self.trimmed(shortVersion)
    let build = Self.trimmed(build)
    let day = Self.buildDay(buildDate)
    let sha = Self.knownCommit(commit)
    guard !version.isEmpty || !build.isEmpty || day != nil || sha != nil else { return nil }
    var label = "Supacode"
    if !version.isEmpty { label += " \(version)" }
    if !build.isEmpty { label += " (\(build))" }
    if let day { label += " · \(day)" }
    if let sha { label += " · \(sha)" }
    return label
  }

  /// The label of the running app, read from `Bundle.main`'s Info.plist: the version and build keys,
  /// and the build date and commit that `scripts/stamp-build-info.sh` stamps for About
  /// (`AppBuildStamp`).
  @MainActor
  static func currentAppLabel() -> String? {
    let info = Bundle.main.infoDictionary
    return appLabel(
      shortVersion: info?["CFBundleShortVersionString"] as? String,
      build: info?["CFBundleVersion"] as? String,
      buildDate: info?[AppBuildStamp.dateKey] as? String,
      commit: info?[AppBuildStamp.commitKey] as? String
    )
  }

  private static func trimmed(_ value: String?) -> String {
    value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  /// The `YYYY-MM-DD` day of a stamped build clock; nil when blank or not shaped like a date.
  private static func buildDay(_ value: String?) -> String? {
    let day = String(Self.trimmed(value).prefix(10))
    let parts = day.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.map(\.count) == [4, 2, 2],
      parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
    else { return nil }
    return day
  }

  /// The stamped short sha; nil when blank or the stamp's own `unknown` placeholder (no git at build).
  private static func knownCommit(_ value: String?) -> String? {
    let sha = Self.trimmed(value)
    guard !sha.isEmpty, sha.caseInsensitiveCompare("unknown") != .orderedSame else { return nil }
    return sha
  }
}

/// The host → relay rename control frame's body (ИД3), sent on `controlConnID`.
nonisolated struct RemoteHostNameMessage: Encodable, Equatable, Sendable {
  var t = "host.name"
  /// Omitted when the name normalizes to nothing.
  var name: String?
}

nonisolated struct RemoteLANCandidate: Encodable, Equatable, Sendable {
  let addrs: [String]
  let port: Int
  /// Lowercase hex SHA-256 of the LAN certificate the phone pins.
  let fp: String
  /// HMAC with the client key over the fingerprint: proves it was not swapped by the relay.
  let fpMac: String
}

nonisolated struct RemoteErrorMessage: Encodable, Equatable, Sendable {
  var t = "error"
  let id: Int?
  let message: String
  /// A machine-readable reason (e.g. `resize_failed`); omitted when none.
  var code: String?
  /// The terminal the error is about (`resize`, `attach_limit`, `image.paste`); omitted when none.
  var contentId: String?

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(message, forKey: .message)
    try container.encodeIfPresent(code, forKey: .code)
    try container.encodeIfPresent(contentId, forKey: .contentId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, message, code, contentId
  }
}

nonisolated struct RemoteListMessage: Encodable, Equatable, Sendable {
  var t = "list"
  let id: Int?
  let repos: [RemoteRepository]
  /// The sidebar's sections in display order; see the protocol doc.
  var sections: [RemoteSection] = []
  /// This host answers `worktrees.refresh`; always true on a host that sends it.
  var canRefreshWorktrees = true
  /// This host answers the sidebar edits (`RemoteSidebarEdit`); always true on a host that sends it.
  var canEditSidebar = true
  /// Repositories can be dragged into another order: the Mac does not sort them by name.
  var canReorderRepositories = false
  /// Repositories whose load failed (not in `repos`); omitted when empty.
  var loadFailures: [RemoteLoadFailure] = []

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(repos, forKey: .repos)
    try container.encode(sections, forKey: .sections)
    try container.encode(canRefreshWorktrees, forKey: .canRefreshWorktrees)
    try container.encode(canEditSidebar, forKey: .canEditSidebar)
    try container.encode(canReorderRepositories, forKey: .canReorderRepositories)
    if !loadFailures.isEmpty { try container.encode(loadFailures, forKey: .loadFailures) }
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, repos, sections, canRefreshWorktrees, canEditSidebar, canReorderRepositories, loadFailures
  }
}

/// The success reply of `image.paste`, sent once the image's path is typed into the terminal.
nonisolated struct RemoteImagePasteMessage: Encodable, Equatable, Sendable {
  var t = "image.paste"
  let id: Int?
  let contentId: String

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(contentId, forKey: .contentId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, contentId
  }
}

/// The reply to `watch`: whether the connection now watches (`RemoteWatch`).
nonisolated struct RemoteWatchMessage: Encodable, Equatable, Sendable {
  var t = "watch"
  let id: Int?
  let on: Bool

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(on, forKey: .on)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, on
  }
}

/// A repository the app could not load (`list.loadFailures`): clients show it
/// as "cannot be read on the Mac: <message>".
nonisolated struct RemoteLoadFailure: Encodable, Equatable, Sendable {
  let repositoryId: String
  let message: String
}

/// The success reply of `worktree.delete`, sent once the app deleted the worktree.
nonisolated struct RemoteWorktreeDeleteMessage: Encodable, Equatable, Sendable {
  var t = "worktree.delete"
  let id: Int?
  let worktreeId: String
  let repositoryId: String

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(worktreeId, forKey: .worktreeId)
    try container.encode(repositoryId, forKey: .repositoryId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, worktreeId, repositoryId
  }
}

/// One sidebar section: a highlight (`active` / `pinned`, worktree rows from
/// any repository), a repository `group` header with its member repositories,
/// or an ungrouped `repository`. Absent fields are omitted on the wire.
nonisolated struct RemoteSection: Encodable, Equatable, Sendable {
  let kind: String
  /// A `group`'s id, for the sidebar edits.
  var groupId: String?
  var title: String?
  var collapsed: Bool?
  var worktreeIds: [String]?
  var repositoryIds: [String]?
  var repositoryId: String?
}

nonisolated struct RemoteRepository: Encodable, Equatable, Sendable {
  let id: String
  let name: String
  /// The sidebar repository group this repository sits in; omitted when none.
  var group: String?
  let worktrees: [RemoteWorktree]
  /// Worktree ids the sidebar lists under this repository, in order; rows
  /// hoisted into Active / Pinned are left out. Empty until set by the source.
  var rowIds: [String] = []
  /// Whether a client may send `worktree.new` for this repository: a git
  /// repository (local or ssh) that is not being removed.
  var canCreateWorktree = false
  /// A plain folder, not a git repository: its one row is the folder itself.
  var isFolder = false
  /// Whether a client may send `worktree.move` here: the Mac does not nest
  /// the repository's worktrees by branch, which fixes their order.
  var canReorderWorktrees = false
}

nonisolated struct RemoteWorktree: Encodable, Equatable, Sendable {
  let id: String
  let name: String
  let branch: String
  let status: String
  let focused: Bool
  let title: String?
  let working: Bool
  let tabs: [RemoteTab]
  /// Whether a client may send `worktree.delete` for this worktree
  /// (`RemoteWorktreeDeleteRejection.check`); absent on old hosts.
  var canDeleteWorktree = false
  /// Pinned on the Mac. `status` does not say it for a main worktree.
  var pinned = false
  /// The arrangement of the tabs into panes and splits; omitted when the
  /// worktree has no terminal tab.
  var layout: RemoteLayout?
}

nonisolated struct RemoteTab: Encodable, Equatable, Sendable {
  let id: String
  let contentId: String
  let title: String
  let focused: Bool
  let working: Bool
  let readOnly: Bool
  let agents: [RemoteAgent]
  /// Closing the tab would interrupt a running program (the Mac's own close-confirmation rule,
  /// `ContentRuntime.closeWouldInterrupt`); a bare shell prompt is not busy. Absent on old hosts.
  var busy = false
  /// The client may offer to read this tab's last message (`speech.get`). Absent on old hosts.
  var canSpeak = false
  var inputReminder: AgentInputReminder?
}

nonisolated struct RemoteAgent: Encodable, Equatable, Sendable {
  let agent: String
  let activity: String
}

nonisolated struct RemoteAttachedMessage: Encodable, Equatable, Sendable {
  var t = "attached"
  let id: Int?
  let contentId: String
  let cols: Int
  let rows: Int
}

nonisolated struct RemoteSizeMessage: Encodable, Equatable, Sendable {
  var t = "size"
  let contentId: String
  let cols: Int
  let rows: Int
}

nonisolated struct RemoteDetachedMessage: Encodable, Equatable, Sendable {
  var t = "detached"
  let contentId: String
  let reason: String
}

nonisolated struct RemoteSuggestMessage: Encodable, Equatable, Sendable {
  var t = "suggest"
  let id: Int?
  let contentId: String
  let suggestions: [String]
}

/// The answer to `tab.new`: the new tab and the content the phone attaches to.
nonisolated struct RemoteTabNewMessage: Encodable, Equatable, Sendable {
  var t = "tab.new"
  let id: Int?
  let worktreeId: String
  let tabId: String
  let contentId: String
}

/// The answer to `tab.close`: the closed tab and the worktree it was in.
nonisolated struct RemoteTabCloseMessage: Encodable, Equatable, Sendable {
  var t = "tab.close"
  let id: Int?
  let tabId: String
  let worktreeId: String

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(tabId, forKey: .tabId)
    try container.encode(worktreeId, forKey: .worktreeId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, tabId, worktreeId
  }
}

/// The answer to `pane.close`: the closed pane and the worktree it was in.
nonisolated struct RemotePaneCloseMessage: Encodable, Equatable, Sendable {
  var t = "pane.close"
  let id: Int?
  let paneId: String
  let worktreeId: String

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(paneId, forKey: .paneId)
    try container.encode(worktreeId, forKey: .worktreeId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, paneId, worktreeId
  }
}

/// The answer to `pane.split`: the NEW pane, its first terminal tab and the
/// content the phone attaches to (`tabId == contentId`).
nonisolated struct RemotePaneSplitMessage: Encodable, Equatable, Sendable {
  var t = "pane.split"
  let id: Int?
  let worktreeId: String
  let paneId: String
  let tabId: String
  let contentId: String

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(worktreeId, forKey: .worktreeId)
    try container.encode(paneId, forKey: .paneId)
    try container.encode(tabId, forKey: .tabId)
    try container.encode(contentId, forKey: .contentId)
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, worktreeId, paneId, tabId, contentId
  }
}

/// The answer to `worktree.new`: the created worktree and, when its first
/// terminal tab is in the layout, that tab and the content to attach to.
/// `tabId` and `contentId` are omitted together when the worktree has no tab.
nonisolated struct RemoteWorktreeNewMessage: Encodable, Equatable, Sendable {
  var t = "worktree.new"
  let id: Int?
  let repositoryId: String
  let worktreeId: String
  let name: String
  var tabId: String?
  var contentId: String?

  // Encode `id` as an explicit null so clients can match on it.
  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(t, forKey: .t)
    try container.encode(id, forKey: .id)
    try container.encode(repositoryId, forKey: .repositoryId)
    try container.encode(worktreeId, forKey: .worktreeId)
    try container.encode(name, forKey: .name)
    if let tabId, let contentId {
      try container.encode(tabId, forKey: .tabId)
      try container.encode(contentId, forKey: .contentId)
    }
  }

  private enum CodingKeys: String, CodingKey {
    case t, id, repositoryId, worktreeId, name, tabId, contentId
  }
}

nonisolated enum RemoteJSON {
  static func encode(_ value: some Encodable) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    // Every payload here is a plain struct of strings, numbers and arrays, so
    // encoding cannot fail; fall back to an empty object rather than crash.
    return (try? encoder.encode(value)) ?? Data("{}".utf8)
  }

  static func decodeInbound(_ data: Data) -> RemoteInboundMessage? {
    if let message = try? JSONDecoder().decode(RemoteInboundMessage.self, from: data) { return message }
    // `worktree.new` answers every request with an integer `id`: a field it
    // does not use (e.g. a non-string `worktreeId`) must not drop it.
    guard let fields = try? JSONDecoder().decode(WorktreeNewFields.self, from: data), fields.t == "worktree.new"
    else { return nil }
    return RemoteInboundMessage(
      t: fields.t, id: fields.id, cols: fields.cols, rows: fields.rows,
      repositoryId: fields.repositoryId, name: fields.name)
  }

  /// The fields `worktree.new` reads, for `decodeInbound`'s fallback.
  private nonisolated struct WorktreeNewFields: Decodable {
    let t: String
    var id: Int?
    var cols: RemoteLenientInt?
    var rows: RemoteLenientInt?
    var repositoryId: RemoteLenientString?
    var name: RemoteLenientString?
  }

  /// `out` messages for terminal bytes, split into base64 payloads of at most
  /// `chunkSize` raw bytes so one agent redraw never becomes one oversized
  /// frame. Built by hand: the content id is a UUID and base64 needs no JSON
  /// escaping, and this runs for every PTY chunk.
  static func outputMessages(contentID: String, bytes: [UInt8], chunkSize: Int = 64 * 1024) -> [String] {
    guard !bytes.isEmpty else { return [] }
    let prefix = "{\"t\":\"out\",\"contentId\":\"" + contentID + "\",\"b64\":\""
    return stride(from: 0, to: bytes.count, by: chunkSize).map { start in
      let end = min(start + chunkSize, bytes.count)
      return prefix + Data(bytes[start..<end]).base64EncodedString() + "\"}"
    }
  }
}

// swiftlint:enable identifier_name
