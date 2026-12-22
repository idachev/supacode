import ComposableArchitecture
import Foundation
import OrderedCollections
import SupacodeSettingsShared

/// Reads the live app state the phone's `list` needs: repositories and their
/// sidebar status from the app store, tabs from each worktree's layout, and
/// per-tab title / agents / working state from the content's `TabChrome`.
@MainActor
final class RemoteSnapshotSource {
  private let store: StoreOf<AppFeature>
  private let terminalManager: WorktreeTerminalManager
  /// The live content of one terminal (`ContentRuntime.liveValue` in the app);
  /// router tests hand in their own, so they can watch a pin without touching
  /// the process-wide registry.
  private let content: @MainActor (ContentID) -> (any TabContent)?

  init(
    store: StoreOf<AppFeature>,
    terminalManager: WorktreeTerminalManager,
    content: @escaping @MainActor (ContentID) -> (any TabContent)? = { ContentRuntime.liveValue.content(for: $0) }
  ) {
    self.store = store
    self.terminalManager = terminalManager
    self.content = content
  }

  nonisolated deinit {}

  /// The full `list` payload: repositories plus the sidebar's sections.
  func listMessage(id: Int?) -> RemoteListMessage {
    var repos = repositories()
    let state = store.withState(\.repositories)
    let structure = state.sidebarStructure
    let listed = Set(repos.map(\.id))
    var sidebarRows: [String: [String]] = [:]
    var sections: [RemoteSection] = []
    for section in structure.sections {
      switch section {
      case .highlight(let kind, let rowIDs):
        sections.append(
          RemoteSection(kind: kind.rawValue, title: kind.title, worktreeIds: rowIDs.map(\.rawValue)))
      case .repositoryGroup(let group):
        // From the display order: a collapsed group has no member sections to read it from.
        let members = structure.displayRepositoryIDs.map(\.rawValue)
          .filter { group.repositoryIDs.contains($0) && listed.contains($0) }
        sections.append(
          RemoteSection(
            kind: "group", groupId: group.id.uuidString, title: group.name, collapsed: group.sidebarCollapsed,
            repositoryIds: members))
      case .repository(let repositoryID, let groups):
        sidebarRows[repositoryID.rawValue] = groups.flatMap(\.rowIDs).map(\.rawValue)
        if !structure.groupedRepositoryIDs.contains(repositoryID) {
          sections.append(RemoteSection(kind: "repository", repositoryId: repositoryID.rawValue))
        }
      case .folder(let repositoryID, let rowID):
        sidebarRows[repositoryID.rawValue] = [rowID.rawValue]
        if !structure.groupedRepositoryIDs.contains(repositoryID) {
          sections.append(RemoteSection(kind: "repository", repositoryId: repositoryID.rawValue))
        }
      case .failedRepository, .environmentBlockedRepository, .placeholder:
        continue
      }
    }
    // Repositories inside a collapsed group have no section: the rows they would show.
    for index in repos.indices {
      repos[index].rowIds =
        sidebarRows[repos[index].id]
        ?? state.sidebarRowIDs(of: RepositoryID(repos[index].id)).map(\.rawValue)
    }
    @Shared(.sidebarSectionSort) var sectionSort: SidebarSectionSort
    return RemoteListMessage(
      id: id, repos: repos, sections: sections, canReorderRepositories: sectionSort.allowsReordering,
      loadFailures: Self.loadFailures(state.loadFailuresByID))
  }

  /// `list.loadFailures`: the repositories whose load failed, by id.
  nonisolated static func loadFailures(_ failures: [Repository.ID: String]) -> [RemoteLoadFailure] {
    failures.sorted { $0.key.rawValue < $1.key.rawValue }.map {
      RemoteLoadFailure(repositoryId: $0.key.rawValue, message: $0.value)
    }
  }

  func repositories() -> [RemoteRepository] {
    let (state, deletions) = store.withState { ($0.repositories, $0.remoteWorktreeDeletions) }
    @Shared(.settingsFile) var settingsFile: SettingsFile
    let groups = settingsFile.repositoryGroups
    let inputs = state.repositories.map { repository in
      let section = state.sidebar.sections[repository.id]
      return RemoteSnapshotBuilder.RepositoryInput(
        id: repository.id.rawValue,
        name: SidebarDisplayName.resolved(custom: section?.title, fallback: repository.name) ?? repository.name,
        group: groups.first { $0.repositoryIDs.contains(repository.id.rawValue) }?.name,
        worktrees: repository.worktrees.map { worktree in
          let status = state.sidebar.status(
            of: worktree.id,
            in: repository.id,
            isMain: state.isMainWorktree(worktree)
          )
          let bucketID = state.sidebar.currentBucket(of: worktree.id, in: repository.id)
          let bucket = bucketID.flatMap { section?.buckets[$0] }
          let item = bucket?.items[worktree.id]
          return RemoteSnapshotBuilder.WorktreeInput(
            id: worktree.id.rawValue,
            name: worktree.name,
            branch: worktree.name,
            status: status,
            focused: worktree.id == state.selectedWorktreeID,
            title: item?.title,
            sidebarIndex: bucket?.items.index(forKey: worktree.id),
            tabs: tabs(of: worktree.id),
            canDeleteWorktree: RemoteWorktreeDeleteRejection.check(
              worktree: worktree, repository: repository, in: state,
              inFlight: deletions[worktree.id] != nil) == nil,
            pinned: bucketID == .pinned,
            layout: layout(of: worktree.id)
          )
        },
        canCreateWorktree: Self.canCreateWorktree(
          isGitRepository: repository.isGitRepository,
          isBeingRemoved: state.removingRepositoryIDs[repository.id] != nil),
        isFolder: !repository.isGitRepository,
        canReorderWorktrees: repository.isGitRepository && !state.sidebarNestWorktreesByBranch
      )
    }
    return RemoteSnapshotBuilder.build(repositories: Array(inputs))
  }

  /// The live grid of a content's terminal, or nil when the content has no
  /// surface and no recorded grid yet.
  func gridSize(contentID: UUID) -> (columns: Int, rows: Int)? {
    let content = self.content(ContentID(rawValue: contentID)) as? TerminalContent
    return content?.gridSize
  }

  /// Sizes a phone-opened terminal the Mac does not show: to exactly the size
  /// the phone asked for (`exact`), or capped so the phone does not get the
  /// whole Mac window's width. False while the terminal has no surface.
  func sizeNewTabGrid(contentID: UUID, columns: Int, rows: Int, exact: Bool) -> Bool {
    let content = self.content(ContentID(rawValue: contentID)) as? TerminalContent
    return content?.capUnmountedGrid(maxColumns: columns, maxRows: rows, exact: exact) ?? false
  }

  /// One try at setting an existing terminal's grid for a client's `resize`.
  /// `.noSurface` while the terminal has no live surface (never started since
  /// launch, or hibernated); the router then wakes it (`wake(contentID:)`).
  func resizeGrid(contentID: UUID, columns: Int, rows: Int) -> RemoteResizeAttempt {
    let content = self.content(ContentID(rawValue: contentID)) as? TerminalContent
    return Self.resizeAttempt(content?.applyRequestedGrid(columns: columns, rows: rows), content: content)
  }

  /// One try at pinning a terminal's grid (a held `resize`): it then survives
  /// the pane's layout changes, window moves and hibernate + wake until
  /// `unpinGrid`. Mapped as `resizeGrid`; on `.noSurface` the pin is already
  /// recorded and the next surface takes it.
  func pinGrid(contentID: UUID, columns: Int, rows: Int) -> RemoteResizeAttempt {
    let content = self.content(ContentID(rawValue: contentID)) as? TerminalContent
    return Self.resizeAttempt(content?.pinGrid(columns: columns, rows: rows), content: content)
  }

  /// Ends a pinned grid; the terminal returns to its pane's size.
  func unpinGrid(contentID: UUID) {
    let content = self.content(ContentID(rawValue: contentID)) as? TerminalContent
    content?.unpinGrid()
  }

  private static func resizeAttempt(
    _ outcome: GhosttySurfaceView.RequestedGridOutcome?,
    content: TerminalContent?
  ) -> RemoteResizeAttempt {
    switch outcome {
    case .applied: .applied
    case .unchanged: .unchanged
    case .notReady: .notReady
    case nil: content?.sessionFailedToStart == true ? .failedToStart : .noSurface
    }
  }

  /// Whether the terminal refuses input (a completed blocking script's parked
  /// shell); the phone must not type where the Mac would not.
  func isReadOnly(contentID: UUID) -> Bool {
    let chrome = self.content(ContentID(rawValue: contentID))?.chrome as? TerminalTabChrome
    return chrome?.isReadOnly ?? false
  }

  /// The tab's chrome lists at least one agent (`TerminalTabChrome.agents`),
  /// whatever its activity.
  func hasAgent(contentID: UUID) -> Bool {
    let chrome = self.content(ContentID(rawValue: contentID))?.chrome as? TerminalTabChrome
    return chrome?.agents.isEmpty == false
  }

  /// Whether `list` shows an agent in this tab: one its hooks reported, or one
  /// recognised from its waiting screen (`agentInputReminders`).
  func listsAgent(contentID: UUID) -> Bool {
    hasAgent(contentID: contentID) || terminalManager.agentInputReminders.ready[contentID] != nil
  }

  /// Whether any worktree currently lists this content as a tab.
  func containsContent(_ contentID: UUID) -> Bool {
    store.withState(\.repositories.repositories).contains { repository in
      repository.worktrees.contains { worktree in
        terminalManager.layoutState(for: worktree.id)?.layout.allContentIDs
          .contains(ContentID(rawValue: contentID)) ?? false
      }
    }
  }

  /// Asks the owning layout to wake the tab of a content whose session has
  /// not started yet (a worktree not opened since launch), the way selecting
  /// it from the CLI does. Returns false when no worktree lists the content.
  func wake(contentID: UUID) -> Bool {
    guard let found = tab(containingContent: ContentID(rawValue: contentID)) else { return false }
    terminalManager.sendLayout(found.worktreeID, .wakeTab(id: found.tabID))
    return true
  }

  /// Closes the tab of a content whose zmx session ended (the user ran `exit`),
  /// as the Mac closes a tab it shows when its shell ends. A tab the Mac does not
  /// show (hibernated, or not started since launch) has no surface to notice the
  /// end, and its next `attach` would wake it with a new shell. Does nothing when
  /// no worktree lists the content.
  func closeTabOfEndedSession(contentID: UUID) {
    let content = ContentID(rawValue: contentID)
    guard let found = tab(containingContent: content) else { return }
    terminalManager.closeTabOfEndedSession(found.tabID, contentID: content, worktreeID: found.worktreeID)
  }

  /// Whether the content is a tab of an ssh worktree: its shell runs on that
  /// host and does not see this Mac's files.
  func isOnSSHHost(contentID: UUID) -> Bool {
    guard let worktreeID = tab(containingContent: ContentID(rawValue: contentID))?.worktreeID else { return false }
    return store.withState(\.repositories.repositories).contains { repository in
      repository.worktrees[id: worktreeID]?.host != nil
    }
  }

  /// The worktree and tab that list a content, or nil when no worktree does.
  private func tab(containingContent content: ContentID) -> (worktreeID: Worktree.ID, tabID: TabID)? {
    for repository in store.withState(\.repositories.repositories) {
      for worktree in repository.worktrees {
        if let tab = terminalManager.layoutState(for: worktree.id)?.layout.tab(containingContent: content)?.tab {
          return (worktreeID: worktree.id, tabID: tab.id)
        }
      }
    }
    return nil
  }

  /// Opens one new terminal tab (the default shell, the worktree's directory)
  /// in a worktree through the terminal command the app's "new tab" action
  /// sends, in the background: the tab is not selected and the window keeps
  /// its worktree. The terminal starts at `startGrid` when the worktree has a
  /// live terminal to measure it on. A `paneID` naming a pane of the
  /// worktree's tabs-per-split layout receives the tab; any other is ignored
  /// (`RemoteLayoutActions.newTabAnchor`). Returns the minted tab id (also its
  /// content id), or why no tab was requested. The tab lands asynchronously;
  /// poll `contentID(ofTab:in:)`.
  func requestNewTab(
    worktreeID raw: String, paneID: String?, startGrid: TerminalStartGrid
  ) -> Result<UUID, RemoteTabNewRejection> {
    let state = store.withState(\.repositories)
    var found: (worktree: Worktree, isArchived: Bool)?
    for repository in state.repositories {
      guard let worktree = repository.worktrees.first(where: { $0.id.rawValue == raw }) else { continue }
      let status = state.sidebar.status(of: worktree.id, in: repository.id, isMain: state.isMainWorktree(worktree))
      found = (worktree, status.isArchived)
      break
    }
    if let rejection = RemoteTabNewRejection.check(
      found: found != nil, isArchived: found?.isArchived ?? false, isMissing: found?.worktree.isMissing ?? false)
    {
      return .failure(rejection)
    }
    guard let worktree = found?.worktree else { return .failure(.unknownWorktree) }
    let tabID = UUID()
    // Same setup-script rule as `AppFeature`'s `.newTerminalInWorktree`.
    let runSetupScript = state.sidebarItems[id: worktree.id]?.lifecycle == .pending
    let layoutState = terminalManager.layoutState(for: worktree.id)
    let anchor = RemoteLayoutActions.newTabAnchor(
      paneID: paneID, layout: layoutState?.layout, mode: layoutState?.mode ?? .tabsPerSplit)
    // The worktree's own directory, not the focused terminal's (a remote
    // worktree's shell starts on the remote, where this is ignored).
    terminalManager.handleCommand(
      .createTab(
        worktree, runSetupScriptIfNew: runSetupScript, id: tabID, focusing: false, anchor: anchor,
        workingDirectory: Self.newTabDirectory(for: worktree), startGrid: startGrid))
    return .success(tabID)
  }

  /// Where a phone-opened tab starts: the worktree's directory for a local
  /// worktree, nil (the remote shell's own) for a remote one.
  nonisolated static func newTabDirectory(for worktree: Worktree) -> String? {
    worktree.host == nil ? worktree.workingDirectory.path(percentEncoded: false) : nil
  }

  /// The content of a tab once the worktree's layout lists it (what `attach`
  /// needs); nil until then.
  func contentID(ofTab tabID: UUID, in worktreeRaw: String) -> UUID? {
    let tab = TabID(rawValue: tabID)
    for repository in store.withState(\.repositories.repositories) {
      guard let worktree = repository.worktrees.first(where: { $0.id.rawValue == worktreeRaw }) else { continue }
      let layout = terminalManager.layoutState(for: worktree.id)?.layout
      return layout?.pane(containingTab: tab)?.tabs[id: tab]?.content.id.rawValue
    }
    return nil
  }

  // MARK: - Layout actions

  /// Every worktree's layout, keyed by the worktree id the phone sees.
  private func layouts() -> [(worktreeID: String, layout: PaneLayout)] {
    store.withState(\.repositories.repositories).flatMap { repository in
      repository.worktrees.compactMap { worktree in
        terminalManager.layoutState(for: worktree.id).map { (worktree.id.rawValue, $0.layout) }
      }
    }
  }

  private func layout(ofWorktree raw: String) -> PaneLayout? {
    terminalManager.layoutState(for: WorktreeID(raw))?.layout
  }

  /// Closes a tab at once, with no confirmation (the phone confirmed), the way
  /// the Mac's own close does. Returns the worktree it was in.
  func requestCloseTab(tabID raw: String?) -> Result<String, RemoteLayoutActionRejection> {
    guard let raw, !raw.isEmpty else { return .failure(.missingTab) }
    guard let tab = UUID(uuidString: raw), let worktreeID = RemoteLayoutActions.locate(tab: tab, in: layouts())
    else { return .failure(.unknownTab) }
    let tabID = TabID(rawValue: tab)
    terminalManager.sendLayout(WorktreeID(worktreeID), .closeTab(id: tabID))
    guard layout(ofWorktree: worktreeID)?.pane(containingTab: tabID) == nil else { return .failure(.tabStillThere) }
    return .success(worktreeID)
  }

  /// Closes a pane and every tab in it at once, with no confirmation. Returns
  /// the worktree it was in.
  func requestClosePane(paneID raw: String?) -> Result<String, RemoteLayoutActionRejection> {
    guard let raw, !raw.isEmpty else { return .failure(.missingPane) }
    guard let pane = UUID(uuidString: raw), let worktreeID = RemoteLayoutActions.locate(pane: pane, in: layouts())
    else { return .failure(.unknownPane) }
    let paneID = PaneID(rawValue: pane)
    terminalManager.sendLayout(WorktreeID(worktreeID), .closePane(id: paneID))
    guard layout(ofWorktree: worktreeID)?.panes[id: paneID] == nil else { return .failure(.paneStillThere) }
    return .success(worktreeID)
  }

  /// Splits a pane through the pane-addressed split command, in the
  /// background (the new pane is not focused). Returns the worktree and the
  /// minted id, which is both the new tab's and its content's; the new pane is
  /// found by polling `paneID(ofTab:in:)`.
  func requestSplitPane(
    paneID raw: String?, direction rawDirection: RemoteLenientString?
  ) -> Result<(worktreeID: String, newID: UUID), RemoteLayoutActionRejection> {
    guard let raw, !raw.isEmpty else { return .failure(.missingSplitPane) }
    guard let direction = RemoteLayoutActions.direction(rawDirection) else { return .failure(.badDirection) }
    guard let pane = UUID(uuidString: raw), let worktreeID = RemoteLayoutActions.locate(pane: pane, in: layouts()),
      let worktree = store.withState(\.repositories.repositories).lazy
        .compactMap({ $0.worktrees[id: WorktreeID(worktreeID)] }).first
    else { return .failure(.unknownPane) }
    let newID = UUID()
    terminalManager.handleCommand(
      .splitPane(worktree, paneToken: pane, direction: direction, input: nil, id: newID, focusing: false))
    return .success((worktreeID, newID))
  }

  /// The pane holding a tab once the worktree's layout lists it; nil until then.
  func paneID(ofTab tabID: UUID, in worktreeRaw: String) -> UUID? {
    layout(ofWorktree: worktreeRaw)?.pane(containingTab: TabID(rawValue: tabID))?.id.rawValue
  }

  // MARK: - New worktree

  /// Whether `list` offers `worktree.new` for a repository: a git repository
  /// (local or ssh) that is not being removed.
  nonisolated static func canCreateWorktree(isGitRepository: Bool, isBeingRemoved: Bool) -> Bool {
    RemoteWorktreeNewRejection.check(found: true, isGitRepository: isGitRepository, isBeingRemoved: isBeingRemoved)
      == nil
  }

  /// Checks the repository and hands the creation to the app
  /// (`.remoteWorktreeNewRequested`) under a fresh pending id, which the
  /// outcome is filed under (`worktreeCreation(pendingID:)`). The app applies
  /// its own name and git rules; this only refuses what it cannot create in.
  func requestNewWorktree(
    repositoryID raw: String, name: String
  ) -> Result<RemoteWorktreeNewStart, RemoteWorktreeNewRejection> {
    let state = store.withState(\.repositories)
    let repository = state.repositories.first { $0.id.rawValue == raw }
    if let rejection = RemoteWorktreeNewRejection.check(
      found: repository != nil,
      isGitRepository: repository?.isGitRepository ?? false,
      isBeingRemoved: repository.map { state.removingRepositoryIDs[$0.id] != nil } ?? false)
    {
      return .failure(rejection)
    }
    guard let repository else { return .failure(.unknownRepository) }
    let pendingID = WorktreeID(WorktreeID.pendingPrefix + "remote-" + UUID().uuidString)
    store.send(.remoteWorktreeNewRequested(repositoryID: repository.id, name: name, pendingID: pendingID))
    return .success(RemoteWorktreeNewStart(pendingID: pendingID, isSSH: repository.host != nil))
  }

  /// Where a remote creation stands; nil once consumed (or never requested).
  func worktreeCreation(pendingID: Worktree.ID) -> AppFeature.RemoteWorktreeCreation? {
    store.withState(\.remoteWorktreeCreations)[pendingID]
  }

  /// The router is done with this creation and its outcome has settled.
  func consumeWorktreeCreation(pendingID: Worktree.ID) {
    store.send(.remoteWorktreeCreationConsumed(pendingID: pendingID))
  }

  /// The router stopped waiting while the creation still runs: the app keeps
  /// the entry as the `worktree_busy` guard and drops it with the outcome.
  func abandonWorktreeCreation(pendingID: Worktree.ID) {
    store.send(.remoteWorktreeCreationAbandoned(pendingID: pendingID))
  }

  /// Whether a remote creation of this repository and (case-insensitive) name
  /// is still running, whether or not its phone still waits (`worktree_busy`).
  func isWorktreeCreationInFlight(repositoryID: String, name: String) -> Bool {
    AppFeature.RemoteWorktreeCreation.isInFlight(
      repositoryID: repositoryID, name: name, in: store.withState(\.remoteWorktreeCreations))
  }

  /// The first terminal tab of a worktree's layout, in `list` order
  /// (`tabs(in:runtime:)`), so `worktree.new`'s `tabId` / `contentId` match the next `list`.
  func firstTerminalTab(of worktreeID: Worktree.ID) -> RemoteWorktreeNewTab? {
    guard let layout = terminalManager.layoutState(for: worktreeID)?.layout else { return nil }
    return Self.firstTerminalTab(in: layout, runtime: ContentRuntime.liveValue)
  }

  /// The first entry of `tabs(in:runtime:)`, as `worktree.new` reports it.
  static func firstTerminalTab(in layout: PaneLayout, runtime: ContentRuntime) -> RemoteWorktreeNewTab? {
    tabs(in: layout, runtime: runtime).first.map { RemoteWorktreeNewTab(tabId: $0.id, contentId: $0.contentId) }
  }

  /// Whether the roster lists this worktree (an ssh creation enters it only
  /// after its repository reload).
  func containsWorktree(_ worktreeID: Worktree.ID) -> Bool {
    store.withState(\.repositories.repositories).contains { $0.worktrees[id: worktreeID] != nil }
  }

  /// What the router's `worktree.new` wait reads (`RemoteHostRouter.runWorktreeNew`).
  /// An ssh worktree's first tab is opened the way `tab.new` opens one, at `grid`.
  func worktreeNewProbes(pendingID: Worktree.ID, grid: RemoteTabNewGrid) -> RemoteWorktreeNewProbes {
    RemoteWorktreeNewProbes(
      creation: { [weak self] in self?.worktreeCreation(pendingID: pendingID) },
      firstTab: { [weak self] worktreeID in
        self?.firstTerminalTab(of: worktreeID)
      },
      openTab: { [weak self] worktreeID in
        guard let self, self.containsWorktree(worktreeID) else { return nil }
        return self.requestNewTab(worktreeID: worktreeID.rawValue, paneID: nil, startGrid: grid.startGrid)
      },
      tabContent: { [weak self] tabID, worktreeID in
        guard let self, let contentID = self.contentID(ofTab: tabID, in: worktreeID.rawValue) else { return nil }
        let sized = self.sizeNewTabGrid(
          contentID: contentID, columns: grid.columns, rows: grid.rows, exact: grid.exact)
        return sized ? contentID : nil
      }
    )
  }

  // MARK: - Sidebar edits

  /// Checks the edit and sends the actions the Mac's own sidebar would; the next `listMessage`
  /// already shows the result.
  func applySidebarEdit(_ edit: RemoteSidebarEdit) -> Result<Void, RemoteSidebarEditRejection> {
    @Shared(.settingsFile) var settingsFile: SettingsFile
    @Shared(.sidebarSectionSort) var sectionSort: SidebarSectionSort
    let plan = RemoteSidebarEditPlan(
      state: store.withState(\.repositories), groups: settingsFile.repositoryGroups, sectionSort: sectionSort,
      newGroupID: UUID())
    return plan.actions(for: edit).map { actions in
      for action in actions { store.send(.repositories(action)) }
    }
  }

  // MARK: - Delete worktree

  /// Checks the worktree with the rule `list` offers `canDeleteWorktree` by and
  /// hands the delete to the app (`.remoteWorktreeDeleteRequested`), whose
  /// outcome is filed under the worktree id (`worktreeDeletion(_:)`).
  func requestDeleteWorktree(
    worktreeID raw: String
  ) -> Result<RemoteWorktreeDeleteStart, RemoteWorktreeDeleteRejection> {
    let (state, deletions) = store.withState { ($0.repositories, $0.remoteWorktreeDeletions) }
    let start: RemoteWorktreeDeleteStart
    switch RemoteWorktreeDeleteRejection.check(worktreeID: raw, in: state, inFlight: false) {
    case .failure(let rejection): return .failure(rejection)
    case .success(let checked): start = checked
    }
    // Any entry, abandoned or settled-but-unconsumed, still guards the worktree.
    guard deletions[start.worktreeID] == nil else { return .failure(.busy) }
    store.send(.remoteWorktreeDeleteRequested(worktreeID: start.worktreeID, repositoryID: start.repositoryID))
    return .success(start)
  }

  /// Where a remote delete stands; nil once consumed (or never requested).
  func worktreeDeletion(_ worktreeID: Worktree.ID) -> AppFeature.RemoteWorktreeDeletion? {
    store.withState(\.remoteWorktreeDeletions)[worktreeID]
  }

  /// The router is done with this delete and its outcome has settled.
  func consumeWorktreeDeletion(_ worktreeID: Worktree.ID) {
    store.send(.remoteWorktreeDeleteConsumed(worktreeID: worktreeID))
  }

  /// The router stopped waiting while the delete still runs: the app keeps the
  /// entry as the `worktree_busy` guard and drops it with the outcome.
  func abandonWorktreeDeletion(_ worktreeID: Worktree.ID) {
    store.send(.remoteWorktreeDeleteAbandoned(worktreeID: worktreeID))
  }

  // MARK: - Refresh worktrees

  /// Reads the git load generation begun so far, then refreshes the way the
  /// Mac's "Refresh Worktrees" does. The reply waits for a load whose result
  /// lands past the returned generation (`loadGenerationCompleted()`).
  func requestRefreshWorktrees() -> Int {
    let started = store.withState(\.repositories.loadGeneration.started)
    store.send(.refreshWorktreesRequested)
    return started
  }

  /// The highest git load generation whose result landed.
  func loadGenerationCompleted() -> Int {
    store.withState(\.repositories.loadGeneration.completed)
  }

  private func layout(of worktreeID: Worktree.ID) -> RemoteLayout? {
    guard let state = terminalManager.layoutState(for: worktreeID) else { return nil }
    return RemoteLayoutBuilder.build(state.layout, mode: state.mode)
  }

  private func tabs(of worktreeID: Worktree.ID) -> [RemoteTab] {
    guard let layout = terminalManager.layoutState(for: worktreeID)?.layout else { return [] }
    return Self.tabs(in: layout, runtime: ContentRuntime.liveValue) { [terminalManager] id in
      terminalManager.agentInputReminders.ready[id]?.reminder
    }
  }

  /// Every terminal tab of a layout in flat pane order (parked split-per-tab
  /// groups included), with the title the strip shows and the agents, working
  /// and read-only state from the content's chrome, and `busy` by the Mac's own
  /// close-confirmation rule. A tab whose content is not registered yet (never
  /// started) reports no agents and not working.
  static func tabs(
    in layout: PaneLayout, runtime: ContentRuntime,
    inputReminder: (UUID) -> AgentInputReminder? = { _ in nil }
  ) -> [RemoteTab] {
    let focusedTabID = layout.focusedPaneID.flatMap { layout.panes[id: $0]?.selectedTabID }
    return layout.panes.flatMap { pane in
      pane.tabs.filter { $0.content.kind == .terminal }.map { tab in
        let chrome = runtime.content(for: tab.content.id)?.chrome as? TerminalTabChrome
        let reminder = inputReminder(tab.content.id.rawValue)
        var agents = (chrome?.agents ?? []).map {
          RemoteAgent(agent: $0.agent.rawValue, activity: $0.activity.rawValue)
        }
        // Older clients already notify on this activity even when no hook is installed.
        if let reminder {
          agents.removeAll { $0.agent == reminder.agent.rawValue }
          agents.append(RemoteAgent(agent: reminder.agent.rawValue, activity: "awaitingInput"))
        }
        return RemoteTab(
          id: tab.id.rawValue.uuidString,
          contentId: tab.content.id.rawValue.uuidString,
          title: TabTitle.resolved(for: tab, chrome: chrome),
          focused: tab.id == focusedTabID,
          working: chrome?.isWorking ?? false,
          readOnly: chrome?.isReadOnly ?? false,
          agents: agents,
          busy: runtime.closeWouldInterrupt(tab.content),
          canSpeak: !agents.isEmpty || (chrome?.canSpeak ?? (tab.content.state.agentSession != nil)),
          inputReminder: reminder
        )
      }
    }
  }
}

/// Why a `tab.new` opened no tab; `message` is what the phone is told.
nonisolated enum RemoteTabNewRejection: Error, Equatable, Sendable {
  case unknownWorktree
  case archivedWorktree
  case missingWorktree

  var message: String {
    switch self {
    case .unknownWorktree: "no such worktree"
    case .archivedWorktree: "the worktree is archived"
    case .missingWorktree: "the worktree directory is missing"
    }
  }

  /// The rejection for a worktree lookup, or nil when a tab may be opened.
  static func check(found: Bool, isArchived: Bool, isMissing: Bool) -> Self? {
    guard found else { return .unknownWorktree }
    if isArchived { return .archivedWorktree }
    if isMissing { return .missingWorktree }
    return nil
  }
}
