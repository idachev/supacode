import Foundation
import SupacodeSettingsShared

/// The remote window's sidebar as plain values (СЛ1–СЛ3): `list.sections` in the host's order,
/// repository rows by `rowIds`, and the load failures. Flat, as the local sidebar's sections: a
/// group is its header, followed by its repositories. Rows carry only plain values, so the
/// sidebar's leaf views can draw them without `Repository` / `Worktree` / `SidebarItemFeature`
/// state (СЛ2). Tabs are not rows: they show in the tab strip above the terminal.
nonisolated enum RemoteSidebarModel {
  /// One worktree row.
  struct Row: Equatable, Identifiable, Sendable {
    let id: String
    let repositoryID: String
    /// The repository's name, for the `repository · worktree` line of Active and Pinned rows.
    let repositoryName: String
    let name: String
    let branch: String
    let status: String
    let isWorking: Bool
    /// Every tab's agents, in tab order.
    let agents: [RemoteClientAgent]
    let canDelete: Bool
    /// The worktree's custom title (СЛ2), nil when it has none.
    var title: String?
    var isPinned = false
    var isFolder = false
    /// The host answers `worktree.pin` and `worktree.unpin`.
    var canPin = false
  }

  enum Section: Equatable, Identifiable, Sendable {
    /// `active` or `pinned`: rows of any repository.
    case highlight(kind: String, title: String, rows: [Row])
    /// A group header. `repositoryIDs` are the members as the host sent them, before the filter;
    /// `sidebarCollapsed` is how this window shows the group.
    case group(RepositoryGroup)
    /// A group header of a host without sidebar edits: only its name and how many repositories
    /// show under it. `memberIDs` as the host sent them, so the identity outlives the filter.
    case plainGroup(title: String, count: Int, memberIDs: [String])
    case repository(Repository)
    /// A repository the Mac could not read (`loadFailures`).
    case loadFailure(repositoryID: String, message: String)

    var id: String {
      switch self {
      case .highlight(let kind, _, _): "highlight:\(kind)"
      case .group(let group): "group:\(group.id.uuidString)"
      // Two groups may share a title; a repository is in one group only.
      case .plainGroup(let title, _, let memberIDs): "group:\(title)|\(memberIDs.joined(separator: ","))"
      case .repository(let repository): "repository:\(repository.id)"
      case .loadFailure(let repositoryID, _): "loadFailure:\(repositoryID)"
      }
    }

    /// The section's rows, top to bottom.
    var rows: [Row] {
      switch self {
      case .highlight(_, _, let rows): rows
      case .repository(let repository): repository.rows
      case .group, .plainGroup, .loadFailure: []
      }
    }

    var group: RepositoryGroup? {
      if case .group(let group) = self { group } else { nil }
    }

    var repository: Repository? {
      if case .repository(let repository) = self { repository } else { nil }
    }
  }

  struct Repository: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let canCreateWorktree: Bool
    let rows: [Row]
    var isGrouped = false
    /// It can be dragged to another place: the Mac does not sort its repositories.
    var canMove = false
    /// Its worktrees can be dragged into another order now (never while filtering).
    var canReorderRows = false

    /// The rows as the Mac keeps them apart: main, pinned and the rest. A row moves only inside
    /// its own run, and never in the main worktree's.
    var runs: [RowRun] {
      var runs: [RowRun] = []
      for row in rows {
        if let index = runs.firstIndex(where: { $0.status == row.status }) {
          runs[index].rows.append(row)
        } else {
          runs.append(RowRun(status: row.status, rows: [row]))
        }
      }
      return runs.map { run in
        var run = run
        run.isReorderable = canReorderRows && ["pinned", "unpinned"].contains(run.status) && run.rows.count > 1
        return run
      }
    }
  }

  struct RowRun: Equatable, Identifiable, Sendable {
    let status: String
    var rows: [Row]
    var isReorderable = false

    var id: String { status }
  }

  /// The host's groups, for the Move to Group menu; empty from a host without sidebar edits.
  static func groups(_ list: RemoteClientList) -> [RepositoryGroup] {
    list.sections.compactMap(group)
  }

  private static func group(_ section: RemoteClientSection) -> RepositoryGroup? {
    guard section.kind == "group", let id = section.groupId.flatMap(UUID.init(uuidString:)) else { return nil }
    return RepositoryGroup(
      id: id, name: section.title ?? "", repositoryIDs: Set(section.repositoryIds ?? []),
      sidebarCollapsed: section.collapsed ?? false)
  }

  /// What a drag of one section to `destination` asks the host for, by the local sidebar's rules
  /// (`SidebarStructure.nativeGroupDrop`, `nativeRepositoryDrop`): a group goes before the next
  /// group header; a repository goes next to a repository and takes its group.
  static func sectionMove(_ sections: [Section], offsets: IndexSet, destination: Int) -> RemoteSidebarEdit? {
    guard offsets.count == 1, let source = offsets.first, sections.indices.contains(source),
      (0...sections.count).contains(destination)
    else { return nil }
    switch sections[source] {
    case .group(let group):
      let next = sections.dropFirst(destination).lazy.compactMap(\.group).first { $0.id != group.id }
      return .moveGroup(group.id, before: next?.id)
    case .repository(let repository) where repository.canMove:
      guard let (target, after) = repositoryTarget(sections, destination: destination), target != repository.id
      else { return nil }
      return .moveRepository(repository.id, target: target, after: after)
    case .repository, .highlight, .plainGroup, .loadFailure:
      return nil
    }
  }

  private static func repositoryTarget(
    _ sections: [Section], destination: Int
  ) -> (id: String, after: Bool)? {
    if destination < sections.count, let next = sections[destination].repository { return (next.id, false) }
    if let last = sections.prefix(destination).reversed().lazy.compactMap(\.repository).first { return (last.id, true) }
    return sections.dropFirst(destination).lazy.compactMap(\.repository).first.map { ($0.id, false) }
  }

  /// What a drag of one worktree row inside its run asks the host for.
  static func rowMove(_ run: RowRun, offsets: IndexSet, destination: Int) -> RemoteSidebarEdit? {
    guard run.isReorderable, offsets.count == 1, let source = offsets.first, run.rows.indices.contains(source),
      (0...run.rows.count).contains(destination), destination != source, destination != source + 1
    else { return nil }
    let target = run.rows.indices.contains(destination) ? run.rows[destination].id : nil
    return .moveWorktree(run.rows[source].id, before: target)
  }

  /// The Select Worktree N chord each row shows while ⌘ or ⌃ is held (НП4), by row id. `rowIDs`
  /// is `sidebarRowIDs`, the order `selectWorktree(slot:)` picks from: row N shows slot N's chord
  /// with the user's overrides; a disabled slot shows nothing, and an id listed twice keeps its first.
  /// Main actor, as `AppShortcuts`.
  @MainActor
  static func shortcutHints(
    rowIDs: [String], overrides: [AppShortcutID: AppShortcutOverride]
  ) -> [String: String] {
    var hints: [String: String] = [:]
    var seen = Set<String>()
    for (slot, id) in rowIDs.prefix(AppShortcuts.worktreeSelection.count).enumerated() {
      guard seen.insert(id).inserted,
        let hint = AppShortcuts.worktreeSelectionShortcutDisplay(atSlot: slot, overrides: overrides)
      else { continue }
      hints[id] = hint
    }
    return hints
  }

  /// `list.sections` in order, rows by `rowIds`, unresolvable ids skipped; `filter` keeps rows whose
  /// repository name, worktree name, branch, title or a tab title it matches, by the local sidebar's
  /// `SidebarFilter` rules (substring, or a few typos for a longer query; same as Android and web).
  /// While filtering, a repository, group or highlight left with no row is dropped; unfiltered, an
  /// empty repository stays (its header offers New Worktree). Load failures follow the sections.
  /// `expansion` is what the window's user chose per group; a group not in it shows as on the Mac.
  /// While filtering every group is expanded.
  /// A list with no `sections` (an older host) shows every repository with all its worktrees.
  static func sections(
    _ list: RemoteClientList, filter: String, expansion: [RepositoryGroup.ID: Bool] = [:]
  ) -> [Section] {
    let index = Index(list, filter: filter)
    var result: [Section] = []
    var seen = Set<String>()
    func append(_ section: Section?) {
      guard let section, seen.insert(section.id).inserted else { return }
      result.append(section)
    }
    if list.sections.isEmpty {
      for repository in list.repos {
        append(index.repository(repository.id, rowIDs: repository.worktrees.map(\.id)).map(Section.repository))
      }
    }
    for section in list.sections {
      switch section.kind {
      case "active", "pinned":
        let rows = (section.worktreeIds ?? []).compactMap(index.row)
        guard !index.isFiltering || !rows.isEmpty else { continue }
        append(.highlight(kind: section.kind, title: section.title ?? section.kind, rows: rows))
      case "group":
        for shown in groupSections(section, index: index, expansion: expansion) { append(shown) }
      case "repository":
        append(section.repositoryId.flatMap { index.repository($0) }.map(Section.repository))
      default:
        continue
      }
    }
    for failure in list.loadFailures where !failure.repositoryId.isEmpty {
      append(.loadFailure(repositoryID: failure.repositoryId, message: failure.message))
    }
    return result
  }

  /// A group's header and, unless it is collapsed, its repositories.
  private static func groupSections(
    _ section: RemoteClientSection, index: Index, expansion: [RepositoryGroup.ID: Bool]
  ) -> [Section] {
    let memberIDs = section.repositoryIds ?? []
    let repositories = memberIDs.compactMap { index.repository($0, isGrouped: true) }
    guard !index.isFiltering || !repositories.isEmpty else { return [] }
    guard var group = group(section) else {
      let header = Section.plainGroup(title: section.title ?? "", count: repositories.count, memberIDs: memberIDs)
      return [header] + repositories.map(Section.repository)
    }
    group.sidebarCollapsed = !index.isFiltering && !(expansion[group.id] ?? !group.sidebarCollapsed)
    return [.group(group)] + (group.sidebarCollapsed ? [] : repositories.map(Section.repository))
  }

  /// The list's worktrees and repositories by id, and the filter.
  private struct Index {
    let worktrees: [String: (worktree: RemoteClientWorktree, repository: RemoteClientRepository)]
    let repositories: [String: RemoteClientRepository]
    /// Nil means no filter.
    let filter: SidebarFilter?
    let canPin: Bool
    let canMoveRepositories: Bool

    var isFiltering: Bool { filter != nil }

    init(_ list: RemoteClientList, filter: String) {
      var worktrees: [String: (RemoteClientWorktree, RemoteClientRepository)] = [:]
      var repositories: [String: RemoteClientRepository] = [:]
      for repository in list.repos {
        if repositories[repository.id] == nil { repositories[repository.id] = repository }
        for worktree in repository.worktrees where worktrees[worktree.id] == nil {
          worktrees[worktree.id] = (worktree, repository)
        }
      }
      self.worktrees = worktrees
      self.repositories = repositories
      self.filter = SidebarFilter(query: filter)
      self.canPin = list.canEditSidebar
      self.canMoveRepositories = list.canReorderRepositories
    }

    /// The row of a worktree id that resolves and passes the filter.
    func row(_ worktreeID: String) -> Row? {
      guard let (worktree, repository) = worktrees[worktreeID], matches(worktree, in: repository) else {
        return nil
      }
      return Row(
        id: worktree.id,
        repositoryID: repository.id,
        repositoryName: repository.name,
        name: worktree.name,
        branch: worktree.branch,
        status: worktree.status,
        isWorking: worktree.working,
        agents: worktree.tabs.flatMap(\.agents),
        canDelete: worktree.canDeleteWorktree,
        title: worktree.title,
        isPinned: worktree.pinned,
        isFolder: repository.isFolder,
        canPin: canPin
      )
    }

    /// The repository with its rows (`rowIDs`, default its `rowIds`); nil when unknown, or when
    /// filtering left it no row.
    func repository(_ repositoryID: String, rowIDs: [String]? = nil, isGrouped: Bool = false) -> Repository? {
      guard let repository = repositories[repositoryID] else { return nil }
      let rows = (rowIDs ?? repository.rowIds).compactMap { id in
        worktrees[id]?.repository.id == repositoryID ? row(id) : nil
      }
      guard !isFiltering || !rows.isEmpty else { return nil }
      return Repository(
        id: repository.id, name: repository.name, canCreateWorktree: repository.canCreateWorktree, rows: rows,
        isGrouped: isGrouped, canMove: canMoveRepositories,
        canReorderRows: repository.canReorderWorktrees && !isFiltering)
    }

    private func matches(_ worktree: RemoteClientWorktree, in repository: RemoteClientRepository) -> Bool {
      guard let filter else { return true }
      let fields = [repository.name, worktree.name, worktree.branch, worktree.title] + worktree.tabs.map(\.title)
      return fields.contains { filter.matches($0) }
    }
  }
}
