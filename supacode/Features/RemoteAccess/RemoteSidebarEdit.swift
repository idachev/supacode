import Foundation
import IdentifiedCollections
import SupacodeSettingsShared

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
    do throws(RemoteSidebarEditRejection) {
      switch type {
      case .newGroup:
        return .success(
          .newGroup(
            name: try name(message), repositoryID: try optional(message.repositoryId, or: .unknownRepository)))
      case .renameGroup: return .success(.renameGroup(try groupID(message), name: try name(message)))
      case .deleteGroup: return .success(.deleteGroup(try groupID(message)))
      case .moveGroup:
        return .success(.moveGroup(try groupID(message), before: try optionalGroupID(message.targetId)))
      case .fillGroup: return .success(.fillGroup(try groupID(message)))
      case .assignRepository:
        return .success(
          .assignRepository(try repositoryID(message), groupID: try optionalGroupID(message.groupId)))
      case .moveRepository:
        guard let target = try optional(message.targetId, or: .unknownRepository) else {
          throw .unknownRepository
        }
        let position = message.position?.value
        guard position == after || position == before else { throw .badPosition }
        return .success(.moveRepository(try repositoryID(message), target: target, after: position == after))
      case .pinWorktree: return .success(.pinWorktree(try worktreeID(message)))
      case .unpinWorktree: return .success(.unpinWorktree(try worktreeID(message)))
      case .moveWorktree:
        return .success(
          .moveWorktree(try worktreeID(message), before: try optional(message.targetId, or: .unknownWorktree)))
      }
    } catch {
      return .failure(error)
    }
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

// MARK: - Applying

/// What a sidebar edit does on the Mac: the same actions its own sidebar sends.
@MainActor
struct RemoteSidebarEditPlan {
  let state: RepositoriesFeature.State
  let groups: [RepositoryGroup]
  let sectionSort: SidebarSectionSort
  /// The id a new group gets.
  let newGroupID: UUID

  func actions(
    for edit: RemoteSidebarEdit
  ) -> Result<[RepositoriesFeature.Action], RemoteSidebarEditRejection> {
    do throws(RemoteSidebarEditRejection) {
      return .success(try checkedActions(for: edit))
    } catch {
      return .failure(error)
    }
  }

  private func checkedActions(
    for edit: RemoteSidebarEdit
  ) throws(RemoteSidebarEditRejection) -> [RepositoriesFeature.Action] {
    switch edit {
    case .newGroup(let name, let repositoryID):
      // Not `repositoryGroupCreation`: that is the name prompt the Mac's user may have open.
      var mutations: [RepositoryGroup.Mutation] = [.create(newGroupID, name)]
      if let repositoryID {
        try checkRepository(repositoryID)
        mutations.append(.assign(repositoryID, newGroupID))
      }
      return mutations.map(RepositoriesFeature.Action.repositoryGroupsChanged)
    case .renameGroup(let groupID, let name):
      try checkGroup(groupID)
      return [.repositoryGroupsChanged(.rename(groupID, name))]
    case .deleteGroup(let groupID):
      try checkGroup(groupID)
      return [.repositoryGroupsChanged(.remove(groupID))]
    case .moveGroup(let groupID, let target):
      try checkGroup(groupID)
      if let target { try checkGroup(target) }
      return [.repositoryGroupsChanged(.move([groupID], before: target))]
    case .fillGroup(let groupID):
      try checkGroup(groupID)
      return [.repositoryGroupsChanged(.assignAll(Set(state.orderedRepositoryIDs().map(\.rawValue)), groupID))]
    case .assignRepository(let repositoryID, let groupID):
      try checkRepository(repositoryID)
      if let groupID { try checkGroup(groupID) }
      return [.repositoryGroupsChanged(.assign(repositoryID, groupID))]
    case .moveRepository(let repositoryID, let target, let after):
      try checkRepository(repositoryID)
      try checkRepository(target)
      guard sectionSort.allowsReordering else { throw .repositoriesSorted }
      return [.repositoryDropped([RepositoryID(repositoryID)], relativeTo: RepositoryID(target), after: after)]
    case .pinWorktree(let worktreeID):
      let worktree = try worktree(worktreeID).worktree
      // Pinning again would move the row to the top of its bucket.
      return state.isWorktreePinned(worktree) ? [] : [.pinWorktree(worktree.id)]
    case .unpinWorktree(let worktreeID):
      let worktree = try worktree(worktreeID).worktree
      return state.isWorktreePinned(worktree) ? [.unpinWorktree(worktree.id)] : []
    case .moveWorktree(let worktreeID, let target):
      return [try moveWorktree(worktreeID, before: target)]
    }
  }

  private func checkGroup(_ groupID: UUID) throws(RemoteSidebarEditRejection) {
    guard groups.contains(where: { $0.id == groupID }) else { throw .unknownGroup }
  }

  private func checkRepository(_ raw: String) throws(RemoteSidebarEditRejection) {
    guard state.orderedRepositoryIDs().contains(RepositoryID(raw)) else { throw .unknownRepository }
  }

  private func worktree(
    _ raw: String
  ) throws(RemoteSidebarEditRejection) -> (worktree: Worktree, repository: Repository) {
    let worktreeID = WorktreeID(raw)
    guard !state.isWorktreeArchived(worktreeID),
      let repository = state.repositories.first(where: { $0.worktrees[id: worktreeID] != nil }),
      let worktree = repository.worktrees[id: worktreeID]
    else { throw .unknownWorktree }
    return (worktree, repository)
  }

  /// The move as offsets in the order its reducer arm reorders: the whole bucket, hoisted rows
  /// included, without the main worktree.
  private func moveWorktree(
    _ raw: String, before target: String?
  ) throws(RemoteSidebarEditRejection) -> RepositoriesFeature.Action {
    let (worktree, repository) = try worktree(raw)
    guard !(state.sidebarNestWorktreesByBranch && repository.isGitRepository) else { throw .worktreesNested }
    let pinned = state.orderedPinnedWorktreeIDs(in: repository)
    let isPinned = pinned.contains(worktree.id)
    let order = isPinned ? pinned : state.orderedUnpinnedWorktreeIDs(in: repository)
    guard let source = order.firstIndex(of: worktree.id) else { throw .worktreeCannotMoveThere }
    var destination = order.endIndex
    if let target {
      guard let index = order.firstIndex(of: WorktreeID(target)) else { throw .worktreeCannotMoveThere }
      destination = index
    }
    return isPinned
      ? .pinnedWorktreesMoved(repositoryID: repository.id, [source], destination)
      : .unpinnedWorktreesMoved(repositoryID: repository.id, [source], destination)
  }
}
