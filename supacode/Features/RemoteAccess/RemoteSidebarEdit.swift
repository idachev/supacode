import Foundation

/// One change of the sidebar's arrangement a client asks for: groups, the order of repositories
/// and worktrees, pins. The host reads it from a message (`resolve`) and the "Remote Mac" window
/// writes it as one (`type`, `fields`), so both ends share one definition of the wire format.
///
/// Rows are named by id and never by position: the client may hold an older list, and it does not
/// show every row the Mac has (hoisted, pending).
nonisolated enum RemoteSidebarEdit: Equatable, Sendable {
  /// A new group, with `repositoryID` in it when given.
  case newGroup(name: String, repositoryID: String?)
  case renameGroup(UUID, name: String)
  case deleteGroup(UUID)
  /// Puts the group right before another one, or last.
  case moveGroup(UUID, before: UUID?)
  /// Puts every repository of the Mac in the group.
  case fillGroup(UUID)
  /// Puts the repository in a group, or (nil) in none.
  case assignRepository(String, groupID: UUID?)
  /// Puts the repository next to `target`, in the target's group (or in none, as the target).
  case moveRepository(String, target: String, after: Bool)
  case pinWorktree(String)
  case unpinWorktree(String)
  /// Puts the worktree right before another one of its repository and bucket, or last in it.
  case moveWorktree(String, before: String?)
}

// MARK: - Wire format

nonisolated extension RemoteSidebarEdit {
  /// The message types, all announced by the capability `sidebar.edit`.
  enum MessageType: String, CaseIterable, Sendable {
    case newGroup = "group.new"
    case renameGroup = "group.rename"
    case deleteGroup = "group.delete"
    case moveGroup = "group.move"
    case fillGroup = "group.fill"
    case assignRepository = "repository.group"
    case moveRepository = "repository.move"
    case pinWorktree = "worktree.pin"
    case unpinWorktree = "worktree.unpin"
    case moveWorktree = "worktree.move"
  }

  private static let after = "after"
  private static let before = "before"

  var type: MessageType {
    switch self {
    case .newGroup: .newGroup
    case .renameGroup: .renameGroup
    case .deleteGroup: .deleteGroup
    case .moveGroup: .moveGroup
    case .fillGroup: .fillGroup
    case .assignRepository: .assignRepository
    case .moveRepository: .moveRepository
    case .pinWorktree: .pinWorktree
    case .unpinWorktree: .unpinWorktree
    case .moveWorktree: .moveWorktree
    }
  }

  /// The message's fields besides `t` and `id`.
  var fields: [String: String] {
    switch self {
    case .newGroup(let name, let repositoryID):
      Self.fields(["name": name, "repositoryId": repositoryID])
    case .renameGroup(let groupID, let name):
      ["groupId": groupID.uuidString, "name": name]
    case .deleteGroup(let groupID), .fillGroup(let groupID):
      ["groupId": groupID.uuidString]
    case .moveGroup(let groupID, let target):
      Self.fields(["groupId": groupID.uuidString, "targetId": target?.uuidString])
    case .assignRepository(let repositoryID, let groupID):
      Self.fields(["repositoryId": repositoryID, "groupId": groupID?.uuidString])
    case .moveRepository(let repositoryID, let target, let after):
      ["repositoryId": repositoryID, "targetId": target, "position": after ? Self.after : Self.before]
    case .pinWorktree(let worktreeID), .unpinWorktree(let worktreeID):
      ["worktreeId": worktreeID]
    case .moveWorktree(let worktreeID, let target):
      Self.fields(["worktreeId": worktreeID, "targetId": target])
    }
  }

  /// The row the edit moves or changes; a new group has none yet.
  var subject: String {
    switch self {
    case .newGroup(let name, _): name
    case .renameGroup(let groupID, _), .deleteGroup(let groupID), .moveGroup(let groupID, _), .fillGroup(let groupID):
      groupID.uuidString
    case .assignRepository(let repositoryID, _), .moveRepository(let repositoryID, _, _): repositoryID
    case .pinWorktree(let worktreeID), .unpinWorktree(let worktreeID), .moveWorktree(let worktreeID, _): worktreeID
    }
  }

  private static func fields(_ fields: [String: String?]) -> [String: String] {
    fields.compactMapValues { $0 }
  }

  /// The edit a message asks for; whether its ids exist is checked against the app's state later
  /// (`RemoteSidebarEditPlan`).
  static func resolve(
    _ type: MessageType, _ message: RemoteInboundMessage
  ) -> Result<Self, RemoteSidebarEditRejection> {
    Result { () throws(RemoteSidebarEditRejection) in
      switch type {
      case .newGroup, .renameGroup, .deleteGroup, .moveGroup, .fillGroup: try groupEdit(type, message)
      case .assignRepository:
        .assignRepository(try repositoryID(message), groupID: try optionalGroupID(message.groupId))
      case .moveRepository: try repositoryMove(message)
      case .pinWorktree: .pinWorktree(try worktreeID(message))
      case .unpinWorktree: .unpinWorktree(try worktreeID(message))
      case .moveWorktree:
        .moveWorktree(try worktreeID(message), before: try optional(message.targetId, or: .unknownWorktree))
      }
    }
  }

  private static func groupEdit(
    _ type: MessageType, _ message: RemoteInboundMessage
  ) throws(RemoteSidebarEditRejection) -> Self {
    switch type {
    case .newGroup:
      .newGroup(name: try name(message), repositoryID: try optional(message.repositoryId, or: .unknownRepository))
    case .renameGroup: .renameGroup(try groupID(message), name: try name(message))
    case .deleteGroup: .deleteGroup(try groupID(message))
    case .moveGroup: .moveGroup(try groupID(message), before: try optionalGroupID(message.targetId))
    default: .fillGroup(try groupID(message))
    }
  }

  private static func repositoryMove(_ message: RemoteInboundMessage) throws(RemoteSidebarEditRejection) -> Self {
    guard let target = try optional(message.targetId, or: .unknownRepository) else { throw .unknownRepository }
    let position = message.position?.value
    guard position == after || position == before else { throw .badPosition }
    return .moveRepository(try repositoryID(message), target: target, after: position == after)
  }

  private static func name(_ message: RemoteInboundMessage) throws(RemoteSidebarEditRejection) -> String {
    let name = (message.name?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw .missingName }
    return name
  }

  private static func groupID(_ message: RemoteInboundMessage) throws(RemoteSidebarEditRejection) -> UUID {
    guard let groupID = try optionalGroupID(message.groupId) else { throw .unknownGroup }
    return groupID
  }

  private static func repositoryID(_ message: RemoteInboundMessage) throws(RemoteSidebarEditRejection) -> String {
    guard let id = try optional(message.repositoryId, or: .unknownRepository) else { throw .unknownRepository }
    return id
  }

  private static func worktreeID(_ message: RemoteInboundMessage) throws(RemoteSidebarEditRejection) -> String {
    guard let id = message.worktreeId, !id.isEmpty else { throw .unknownWorktree }
    return id
  }

  /// nil only when the field is absent: a malformed one is refused, never read as "none".
  private static func optionalGroupID(
    _ field: RemoteLenientString?
  ) throws(RemoteSidebarEditRejection) -> UUID? {
    guard let raw = try optional(field, or: .unknownGroup) else { return nil }
    guard let groupID = UUID(uuidString: raw) else { throw .unknownGroup }
    return groupID
  }

  private static func optional(
    _ field: RemoteLenientString?, or rejection: RemoteSidebarEditRejection
  ) throws(RemoteSidebarEditRejection) -> String? {
    guard let field else { return nil }
    guard let value = field.value, !value.isEmpty else { throw rejection }
    return value
  }
}

/// Why a sidebar edit is refused; the client gets `message` with `code`. The app's own actions
/// drop a bad edit without a word, so the host checks first.
nonisolated enum RemoteSidebarEditRejection: Error, Equatable, Sendable {
  case missingName
  case unknownGroup
  case unknownRepository
  case badPosition
  case unknownWorktree
  /// The Mac sorts its repositories by name.
  case repositoriesSorted
  /// The Mac nests the repository's worktrees by branch, which fixes their order.
  case worktreesNested
  /// A main worktree, or a target in another repository or bucket.
  case worktreeCannotMoveThere

  var code: String {
    switch self {
    case .missingName, .unknownGroup: "group_invalid"
    case .unknownRepository, .badPosition: "repository_invalid"
    case .unknownWorktree, .worktreeCannotMoveThere: RemoteWorktreeNewErrorCode.invalid
    case .repositoriesSorted: "repository_unsupported"
    case .worktreesNested: RemoteWorktreeNewErrorCode.unsupported
    }
  }

  var message: String {
    switch self {
    case .missingName: "a group needs a name"
    case .unknownGroup: "no such group"
    case .unknownRepository: "no such repository"
    case .badPosition: "position must be before or after"
    case .unknownWorktree: "no such worktree"
    case .repositoriesSorted: "the Mac sorts its repositories by name"
    case .worktreesNested: "the Mac nests this repository's worktrees by branch"
    case .worktreeCannotMoveThere: "the worktree cannot be moved there"
    }
  }
}
