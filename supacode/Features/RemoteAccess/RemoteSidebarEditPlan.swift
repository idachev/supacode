import Foundation
import IdentifiedCollections
import SupacodeSettingsShared

/// What a sidebar edit does on the Mac: the same actions its own sidebar sends.
@MainActor
struct RemoteSidebarEditPlan {
  typealias Action = RepositoriesFeature.Action
  typealias Rejection = RemoteSidebarEditRejection

  let state: RepositoriesFeature.State
  let groups: [RepositoryGroup]
  let sectionSort: SidebarSectionSort
  /// The id a new group gets.
  let newGroupID: UUID

  func actions(for edit: RemoteSidebarEdit) -> Result<[Action], Rejection> {
    Result { () throws(Rejection) in
      switch edit {
      case .newGroup, .renameGroup, .deleteGroup, .moveGroup, .fillGroup, .assignRepository:
        try groupMutations(for: edit).map(Action.repositoryGroupsChanged)
      case .moveRepository(let repositoryID, let target, let after):
        [try moveRepository(repositoryID, target: target, after: after)]
      case .pinWorktree(let worktreeID): try setPinned(true, worktreeID)
      case .unpinWorktree(let worktreeID): try setPinned(false, worktreeID)
      case .moveWorktree(let worktreeID, let target): [try moveWorktree(worktreeID, before: target)]
      }
    }
  }

  // MARK: - Groups

  private func groupMutations(for edit: RemoteSidebarEdit) throws(Rejection) -> [RepositoryGroup.Mutation] {
    switch edit {
    case .newGroup(let name, let repositoryID):
      return try newGroup(name, repositoryID: repositoryID)
    case .renameGroup(let groupID, let name):
      return [.rename(try known(groupID), name)]
    case .deleteGroup(let groupID):
      return [.remove(try known(groupID))]
    case .moveGroup(let groupID, let target):
      return [.move([try known(groupID)], before: try known(target))]
    case .fillGroup(let groupID):
      return [.assignAll(Set(state.orderedRepositoryIDs().map(\.rawValue)), try known(groupID))]
    case .assignRepository(let repositoryID, let groupID):
      return [.assign(try known(repositoryID), try known(groupID))]
    case .moveRepository, .pinWorktree, .unpinWorktree, .moveWorktree:
      return []
    }
  }

  /// Not `repositoryGroupCreation`: that is the name prompt the Mac's user may have open.
  private func newGroup(_ name: String, repositoryID: String?) throws(Rejection) -> [RepositoryGroup.Mutation] {
    guard let repositoryID else { return [.create(newGroupID, name)] }
    return [.create(newGroupID, name), .assign(try known(repositoryID), newGroupID)]
  }

  private func known(_ groupID: UUID) throws(Rejection) -> UUID {
    guard groups.contains(where: { $0.id == groupID }) else { throw .unknownGroup }
    return groupID
  }

  private func known(_ groupID: UUID?) throws(Rejection) -> UUID? {
    guard let groupID else { return nil }
    return try known(groupID) as UUID
  }

  // MARK: - Repositories

  private func known(_ repositoryID: String) throws(Rejection) -> String {
    guard state.orderedRepositoryIDs().contains(RepositoryID(repositoryID)) else { throw .unknownRepository }
    return repositoryID
  }

  private func moveRepository(_ repositoryID: String, target: String, after: Bool) throws(Rejection) -> Action {
    let moved = RepositoryID(try known(repositoryID))
    let anchor = RepositoryID(try known(target))
    guard sectionSort.allowsReordering else { throw .repositoriesSorted }
    return .repositoryDropped([moved], relativeTo: anchor, after: after)
  }

  // MARK: - Worktrees

  private func worktree(_ raw: String) throws(Rejection) -> (worktree: Worktree, repository: Repository) {
    let worktreeID = WorktreeID(raw)
    guard !state.isWorktreeArchived(worktreeID),
      let repository = state.repositories.first(where: { $0.worktrees[id: worktreeID] != nil }),
      let worktree = repository.worktrees[id: worktreeID]
    else { throw .unknownWorktree }
    return (worktree, repository)
  }

  /// Nothing when the row already is so: pinning again would move it to the top of its bucket.
  private func setPinned(_ pinned: Bool, _ raw: String) throws(Rejection) -> [Action] {
    let worktree = try worktree(raw).worktree
    guard state.isWorktreePinned(worktree) != pinned else { return [] }
    return [pinned ? .pinWorktree(worktree.id) : .unpinWorktree(worktree.id)]
  }

  /// The move as offsets in the order its reducer arm reorders: the whole bucket, hoisted rows
  /// included, without the main worktree.
  private func moveWorktree(_ raw: String, before target: String?) throws(Rejection) -> Action {
    let (worktree, repository) = try worktree(raw)
    guard !(state.sidebarNestWorktreesByBranch && repository.isGitRepository) else { throw .worktreesNested }
    let pinned = state.orderedPinnedWorktreeIDs(in: repository)
    let isPinned = pinned.contains(worktree.id)
    let order = isPinned ? pinned : state.orderedUnpinnedWorktreeIDs(in: repository)
    guard let source = order.firstIndex(of: worktree.id),
      let destination = target.map({ order.firstIndex(of: WorktreeID($0)) }) ?? order.endIndex
    else { throw .worktreeCannotMoveThere }
    return isPinned
      ? .pinnedWorktreesMoved(repositoryID: repository.id, [source], destination)
      : .unpinnedWorktreesMoved(repositoryID: repository.id, [source], destination)
  }
}
