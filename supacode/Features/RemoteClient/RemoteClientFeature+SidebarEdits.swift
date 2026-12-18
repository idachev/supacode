import ComposableArchitecture
import Foundation
import SupacodeSettingsShared

// The arrangement of the sidebar: groups, order and pins are the Mac's and change by request;
// only a group's collapsed state is this window's own.
extension RemoteClientFeature {
  func reduceSidebarEdits(_ state: inout State, _ action: Action) -> Effect<Action> {
    switch action {
    case .groupCreation(let creation):
      return reduceGroupCreation(&state, creation)

    case .groupChanged(.sidebarExpanded(let groupID, let isExpanded)):
      // While filtering every group shows expanded: a choice the user cannot see is not kept.
      guard SidebarFilter(query: state.filterText) == nil else { return .none }
      state.groupExpansion[groupID] = isExpanded
      rebuildSidebar(&state)
      return .none

    case .groupChanged(let mutation):
      return enqueue(Self.edits(for: mutation), state: &state)

    case .sidebarEdited(let edit):
      return enqueue([edit], state: &state)

    case .requestFinished(let key, let result):
      return editFinished(key: key, result, state: &state)

    default:
      return .none
    }
  }

  private func reduceGroupCreation(
    _ state: inout State, _ creation: RepositoryGroupDraft.Action
  ) -> Effect<Action> {
    switch creation {
    case .request(let repositoryID):
      state.groupDraft = RepositoryGroupDraft(repositoryID: repositoryID)
    case .nameChanged(let name):
      state.groupDraft?.name = name
    case .cancel:
      state.groupDraft = nil
    case .confirm:
      guard let draft = state.groupDraft, draft.canSave else { return .none }
      state.groupDraft = nil
      let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
      return enqueue([.newGroup(name: name, repositoryID: draft.repositoryID)], state: &state)
    }
    return .none
  }

  /// One edit runs at a time, in the order the user made them: two changes of one row would
  /// otherwise race, or the second be dropped as already in flight.
  private func enqueue(_ edits: [RemoteSidebarEdit], state: inout State) -> Effect<Action> {
    guard state.list?.canEditSidebar == true, !edits.isEmpty else { return .none }
    let isIdle = state.sidebarEdits.isEmpty
    state.sidebarEdits += edits
    return isIdle ? sendNextEdit(&state) : .none
  }

  /// The host answers with the `list` that shows the edit, so the rows move then.
  private func sendNextEdit(_ state: inout State) -> Effect<Action> {
    guard let edit = state.sidebarEdits.first else { return .none }
    return request(
      key: edit.requestKey, edit.type.rawValue, edit.fields, timeout: Timeout.sidebarEdit, state: &state)
  }

  /// Runs after `reduceRequests`, which has freed the key. A refused edit does not stop those
  /// behind it; without an answer they would fail the same way, so they go.
  private func editFinished(
    key: String, _ result: Result<[String: String], RemoteClientRequestError>, state: inout State
  ) -> Effect<Action> {
    guard state.sidebarEdits.first?.requestKey == key else { return .none }
    if case .failure(let error) = result, error.kind != .host {
      state.sidebarEdits = []
      return .none
    }
    state.sidebarEdits.removeFirst()
    return sendNextEdit(&state)
  }

  /// The edits of a change the shared group controls send. Collapsing is handled before, and the
  /// Settings list's own state has no place here.
  private static func edits(for mutation: RepositoryGroup.Mutation) -> [RemoteSidebarEdit] {
    switch mutation {
    case .rename(let groupID, let name): [.renameGroup(groupID, name: name)]
    case .remove(let groupID): [.deleteGroup(groupID)]
    case .assign(let repositoryID, let groupID): [.assignRepository(repositoryID, groupID: groupID)]
    case .assignAll(let repositoryIDs, let groupID):
      repositoryIDs.sorted().map { .assignRepository($0, groupID: groupID) }
    case .create, .move, .sidebarExpanded, .settingsExpanded: []
    }
  }

  /// Each group starts as the Mac shows it and is then this window's own.
  func startGroupExpansion(_ state: inout State) {
    let groups = state.list.map(RemoteSidebarModel.groups) ?? []
    state.groupExpansion = Dictionary(
      groups.map { ($0.id, state.groupExpansion[$0.id] ?? !$0.sidebarCollapsed) },
      uniquingKeysWith: { first, _ in first })
  }

  /// The sidebar of the last `list`, under the filter and the window's collapsed groups.
  func rebuildSidebar(_ state: inout State) {
    state.sidebarSections =
      state.list.map {
        RemoteSidebarModel.sections($0, filter: state.filterText, expansion: state.groupExpansion)
      } ?? []
    state.sidebarGroups = state.list.map(RemoteSidebarModel.groups) ?? []
  }
}

extension RemoteSidebarEdit {
  fileprivate var requestKey: String { RemoteClientFeature.RequestKey.make(type.rawValue, subject) }
}
