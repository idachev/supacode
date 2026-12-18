import ComposableArchitecture
import Sharing
import SupacodeSettingsShared
import SwiftUI

/// The remote window's sidebar (ОБ1): the Mac's `list.sections` as local Supacode draws its own,
/// repository by repository with worktree rows (no tab rows), under the filter field. The list
/// reads the cached sections; each row draws only the plain values of its `Row`, so a pushed
/// `list` re-renders only the rows whose values changed.
struct RemoteSidebarView: View {
  @Bindable var store: StoreOf<RemoteClientFeature>
  var isFilterFocused: FocusState<Bool>.Binding
  /// The effective "Filter Sidebar" shortcut, shown in the field's tooltip.
  let filterShortcut: AppShortcut?
  /// Hands the keyboard back to the selected terminal (Esc in the filter field).
  let focusTerminal: () -> Void

  @Shared(.appStorage("worktreeRowHideSubtitleOnMatch")) private var hideSubtitleOnMatch = true
  @Shared(.settingsFile) private var settingsFile
  @Environment(CommandKeyObserver.self) private var commandKeyObserver

  var body: some View {
    let sections = store.sidebarSections
    // ⌃1…⌃9 on the rows they pick (НП4); empty while the hints are hidden, so the rows' `==` holds.
    let shortcutHints =
      commandKeyObserver.isPressed
      ? RemoteSidebarModel.shortcutHints(
        rowIDs: store.sidebarRowIDs, overrides: settingsFile.global.shortcutOverrides)
      : [:]
    let busy = store.busyRequests
    // Repository id → the name of the worktree `worktree.new` is creating there.
    let creating = store.creatingWorktrees.mapValues(\.name)
    let canEdit = store.list?.canEditSidebar == true
    let repositoryIDs = Set(store.list?.repos.map(\.id) ?? [])
    // No reordering while filtered: the hidden sections would make a drop position ambiguous.
    let canMoveSections = canEdit && SidebarFilter(query: store.filterText) == nil
    let selectedID = store.selectedWorktreeID
    let selection = Binding<String?>(
      get: { selectedID },
      set: { id in
        guard let id, id != selectedID else { return }
        store.send(.worktreeSelected(id))
      }
    )
    List(selection: selection) {
      ForEach(sections) { section in
        RemoteSidebarSectionView(
          section: section, groups: store.sidebarGroups, repositoryIDs: repositoryIDs, canEdit: canEdit,
          busyRequests: busy, creatingWorktrees: creating, hideSubtitleOnMatch: hideSubtitleOnMatch,
          shortcutHints: shortcutHints, store: store
        )
        .itemProvider { dragItem(section) }
      }
      .onMove(perform: canMoveSections ? { moveSection(sections, $0, $1) } : nil)
    }
    .listStyle(.sidebar)
    .overlay {
      let query = store.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
      if sections.isEmpty, !query.isEmpty {
        ContentUnavailableView.search(text: query)
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      SidebarFilterField(
        query: $store.filterText.sending(\.filterChanged),
        isFocused: isFilterFocused,
        shortcut: filterShortcut,
        onEscape: {
          store.send(.filterChanged(""))
          focusTerminal()
        }
      )
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      RemoteSidebarBottomBar(store: store)
    }
    .modifier(
      RepositoryGroupNamePrompt(draft: store.groupDraft) {
        store.send(.groupCreation($0))
      }
    )
    // No connection (БН3): the rows show the last list, and the whole sidebar dims until the Mac
    // answers again.
    .opacity(store.isLinkDown ? 0.5 : 1)
  }

  private func moveSection(_ sections: [RemoteSidebarModel.Section], _ offsets: IndexSet, _ destination: Int) {
    guard let edit = RemoteSidebarModel.sectionMove(sections, offsets: offsets, destination: destination) else {
      return
    }
    store.send(.sidebarEdited(edit))
  }

  private func dragItem(_ section: RemoteSidebarModel.Section) -> NSItemProvider? {
    switch section {
    case .group(let group):
      RepositoryGroupOrderDragItem(groupID: group.id).itemProvider()
    case .repository(let repository):
      RepositoryGroupDragItem(repositoryID: repository.id, hostID: store.dragHostID).itemProvider()
    case .highlight, .plainGroup, .loadFailure:
      nil
    }
  }
}

extension RemoteClientFeature.State {
  /// Marks a dragged repository as this Mac's. Never nil, which means the local sidebar: an old
  /// relay lists no hosts.
  fileprivate var dragHostID: String { selectedHostID ?? "" }
}

/// One section of the Mac's sidebar.
private struct RemoteSidebarSectionView: View {
  /// How far a group's repositories sit in from the group row, as in the local sidebar.
  static let groupMemberIndent: CGFloat = 12

  let section: RemoteSidebarModel.Section
  let groups: [RepositoryGroup]
  /// Every repository of the Mac that can be dragged here.
  let repositoryIDs: Set<String>
  /// The Mac takes sidebar edits.
  let canEdit: Bool
  let busyRequests: Set<String>
  /// Repository id → the name of the worktree being created there.
  let creatingWorktrees: [String: String]
  let hideSubtitleOnMatch: Bool
  /// Row id → its Select Worktree N chord, while the hints show.
  let shortcutHints: [String: String]
  let store: StoreOf<RemoteClientFeature>

  var body: some View {
    switch section {
    case .highlight(let kind, let title, let rows):
      Section {
        ForEach(rows) { row in
          rowView(row, isHighlighted: true)
        }
      } header: {
        HStack(spacing: 4) {
          Text(title)
          SidebarHighlightHeaderDot(color: kind == "pinned" ? .orange : .blue)
        }
        .appFontInheriting(.subheadline, weight: .semibold)
      }
      .moveDisabled(true)
    case .group(let group):
      RepositoryGroupHeader(
        group: group, surface: .sidebar, repositoryIDs: repositoryIDs, hostID: store.dragHostID,
        moveAll: { store.send(.sidebarEdited(.fillGroup(group.id))) },
        send: { store.send(.groupChanged($0)) }
      )
      .selectionDisabled()
      // Stable, and never a worktree row's id.
      .id("groupHeader:\(section.id)")
    case .plainGroup(let title, let count, _):
      RemoteSidebarGroupRow(title: title, count: count)
        .moveDisabled(true)
        .id("groupHeader:\(section.id)")
    case .repository(let repository):
      repositorySection(repository, indent: repository.isGrouped ? Self.groupMemberIndent : 0)
    case .loadFailure(_, let message):
      Section {
        Label {
          Text("Cannot be read on the Mac: \(message)")
            .appFont(.footnote)
            .foregroundStyle(.secondary)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
        }
        .selectionDisabled()
      } header: {
        EmptyView()
      }
      .moveDisabled(true)
    }
  }

  private func repositorySection(_ repository: RemoteSidebarModel.Repository, indent: CGFloat) -> some View {
    let createKey = RemoteClientFeature.RequestKey.make("worktree.new", repository.id)
    return Section {
      ForEach(repository.runs) { run in
        rowRun(run, indent: indent)
      }
      // Until the list holds the new worktree: the Mac may take a while to create it.
      if let name = creatingWorktrees[repository.id] {
        RemoteCreatingWorktreeRow(name: name)
          .padding(.leading, indent)
          .moveDisabled(true)
      }
    } header: {
      RepoSectionHeaderView(name: repository.name, customTitle: nil, color: nil, isRemoving: false)
        .padding(.leading, indent)
        .contentShape(.dragPreview, .rect)
    }
    .sectionActions {
      if canEdit { optionsMenu(repository) }
      if repository.canCreateWorktree {
        RemoteNewWorktreeButton(repositoryName: repository.name, isBusy: busyRequests.contains(createKey)) {
          store.send(.newWorktreeTapped(repositoryID: repository.id))
        }
      }
    }
    // An explicit identity, so the list's diff keeps the section when a pushed `list` adds a row.
    // Prefixed: a main worktree's row id is its repository's id.
    .id("repository:\(repository.id)")
  }

  private func rowRun(_ run: RemoteSidebarModel.RowRun, indent: CGFloat) -> some View {
    ForEach(run.rows) { row in
      rowView(row, isHighlighted: false)
        .padding(.leading, indent)
        .moveDisabled(!run.isReorderable)
    }
    .onMove(perform: run.isReorderable ? { moveRow(run, $0, $1) } : nil)
  }

  private func moveRow(_ run: RemoteSidebarModel.RowRun, _ offsets: IndexSet, _ destination: Int) {
    guard let edit = RemoteSidebarModel.rowMove(run, offsets: offsets, destination: destination) else { return }
    store.send(.sidebarEdited(edit))
  }

  private func optionsMenu(_ repository: RemoteSidebarModel.Repository) -> some View {
    Menu {
      RepositoryGroupPickerMenu(
        repositoryID: repository.id, groups: groups,
        requestCreation: { store.send(.groupCreation(.request($0))) },
        send: { store.send(.groupChanged($0)) })
    } label: {
      Image(systemName: "ellipsis")
        .accessibilityLabel("Options")
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .menuStyle(.secondaryToolbar)
    .help("Options for \(repository.name)")
  }

  private func rowView(_ row: RemoteSidebarModel.Row, isHighlighted: Bool) -> some View {
    RemoteSidebarRow(
      row: row,
      isHighlighted: isHighlighted,
      hideSubtitleOnMatch: hideSubtitleOnMatch,
      isDeleting: busyRequests.contains(RemoteClientFeature.RequestKey.make("worktree.delete", row.id)),
      shortcutHint: shortcutHints[row.id],
      store: store
    )
    .equatable()
    .tag(row.id)
  }
}

/// A repository group of a Mac without sidebar edits: its name and how many repositories show
/// under it. It always shows its repositories.
private struct RemoteSidebarGroupRow: View {
  let title: String
  let count: Int

  var body: some View {
    HStack {
      Label(title, systemImage: "folder")
      Spacer()
      Text("\(count)")
        .foregroundStyle(.secondary)
        .padding(.trailing, 4)
    }
    .appFont(.body)
    .fontWeight(.semibold)
    .selectionDisabled()
  }
}

/// One worktree row, drawn from its plain values only. `==` ignores the store, which the row
/// only sends to.
private struct RemoteSidebarRow: View, Equatable {
  let row: RemoteSidebarModel.Row
  /// In Active / Pinned: the subtitle reads `repository · worktree`.
  let isHighlighted: Bool
  let hideSubtitleOnMatch: Bool
  let isDeleting: Bool
  /// The row's Select Worktree N chord while ⌘ or ⌃ is held; it takes the badges' place.
  let shortcutHint: String?
  let store: StoreOf<RemoteClientFeature>

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.row == rhs.row && lhs.isHighlighted == rhs.isHighlighted
      && lhs.hideSubtitleOnMatch == rhs.hideSubtitleOnMatch && lhs.isDeleting == rhs.isDeleting
      && lhs.shortcutHint == rhs.shortcutHint
  }

  var body: some View {
    let isMain = row.status == "main"
    let resolved = ResolvedRowDisplay(
      kind: .gitWorktree,
      branchName: row.branch,
      worktreeName: isMain ? nil : row.name,
      isMainWorktree: isMain,
      isPinned: row.status == "pinned",
      hideSubtitle: false,
      hideSubtitleOnMatch: hideSubtitleOnMatch,
      highlightSubtitle: isHighlighted
        ? SidebarHighlightRepoTag(repoName: row.repositoryName, repoColor: nil, hostInfo: nil) : nil,
      customTitle: row.title
    )
    Label {
      HStack(spacing: 8) {
        TitleView(
          name: resolved.name,
          subtitle: resolved.subtitle,
          accent: resolved.accent,
          customTint: nil,
          isLifecycleBusy: isDeleting,
          isTaskRunning: row.isWorking
        )
        .equatable()
        Spacer(minLength: 0)
        // Cross-faded in place, as on a local row.
        ZStack(alignment: .trailing) {
          RemoteAgentBadges(agents: row.agents, size: 16)
            .fixedSize(horizontal: true, vertical: false)
            .opacity(shortcutHint == nil ? 1 : 0)
          Text(shortcutHint ?? "")
            .appFont(.caption)
            .foregroundStyle(.secondary)
            .opacity(shortcutHint == nil ? 0 : 1)
        }
        .animation(.easeInOut(duration: 0.15), value: shortcutHint == nil)
      }
    } icon: {
      IconContent(
        isFolder: false,
        isRemote: false,
        isMissing: false,
        icon: .branch,
        checkBadgeState: nil,
        reviewDecision: nil,
        rowState: isDeleting ? .deleting : .idle
      )
      .equatable()
    }
    .labelStyle(.verticallyCentered)
    .listRowInsets(.trailing, 4)
    .listRowInsets(.vertical, 6)
    .contextMenu {
      if row.canPin { pinButton }
      if row.canDelete {
        Button("Delete Worktree…", systemImage: "trash", role: .destructive) {
          store.send(.deleteWorktreeTapped(worktreeID: row.id))
        }
        .help("Delete this worktree on the Mac; its branch stays")
        .disabled(isDeleting)
      }
    }
  }

  @ViewBuilder private var pinButton: some View {
    let noun = row.isFolder ? "Folder" : "Worktree"
    if row.isPinned {
      Button("Unpin \(noun)", systemImage: "pin.slash") { store.send(.sidebarEdited(.unpinWorktree(row.id))) }
        .help("Unpin it on the Mac")
    } else {
      Button("Pin \(noun)", systemImage: "pin") { store.send(.sidebarEdited(.pinWorktree(row.id))) }
        .help("Pin it on the Mac")
    }
    Divider()
  }
}

/// The agents of a remote row or tab, as the local avatar group draws them: attention first. An
/// agent or activity this Mac's Supacode does not know is left out rather than guessed.
struct RemoteAgentBadges: View {
  let agents: [RemoteClientAgent]
  let size: CGFloat

  var body: some View {
    let instances = Self.instances(agents)
    if !instances.isEmpty {
      AgentAvatarGroupView(instances: instances, size: size)
    }
  }

  static func instances(_ agents: [RemoteClientAgent]) -> [AgentPresenceFeature.AgentInstance] {
    let known = agents.compactMap { agent -> AgentPresenceFeature.AgentInstance? in
      guard let kind = SkillAgent(rawValue: agent.agent),
        let activity = AgentPresenceFeature.Activity(rawValue: agent.activity)
      else { return nil }
      return AgentPresenceFeature.AgentInstance(agent: kind, activity: activity)
    }
    // Stable: attention first, the rest in the Mac's tab order.
    return known.filter(\.activity.isAttention) + known.filter { !$0.activity.isAttention }
  }
}

/// The repository header's "+": New Worktree… on the Mac.
private struct RemoteNewWorktreeButton: View {
  let repositoryName: String
  let isBusy: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "plus")
        .accessibilityLabel("New Worktree")
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isBusy)
    .foregroundStyle(.secondary)
    .help(
      isBusy ? "Creating a worktree in \(repositoryName) on the Mac…" : "New Worktree in \(repositoryName) on the Mac"
    )
    .padding(.trailing, 4)
  }
}

/// The row of a worktree `worktree.new` is creating, drawn from its name only.
private struct RemoteCreatingWorktreeRow: View {
  let name: String

  var body: some View {
    Label {
      Text("Creating \(name)…")
        .lineLimit(1)
        .truncationMode(.middle)
        .foregroundStyle(.secondary)
    } icon: {
      ProgressView()
        .controlSize(.small)
    }
    .appFont(.body)
    .help("The Mac is creating the worktree \(name)")
    .accessibilityElement(children: .combine)
    .selectionDisabled()
  }
}

/// Under the list: Refresh Worktrees and New Group, each when the Mac offers it.
private struct RemoteSidebarBottomBar: View {
  let store: StoreOf<RemoteClientFeature>

  var body: some View {
    let canRefresh = store.list?.canRefreshWorktrees == true
    let canEdit = store.list?.canEditSidebar == true
    if canRefresh || canEdit {
      HStack {
        if canRefresh {
          RemoteSidebarRefreshButton(
            isBusy: store.busyRequests.contains(RemoteClientFeature.RequestKey.make("worktrees.refresh", nil))
          ) {
            store.send(.refreshTapped)
          }
        }
        Spacer()
        if canEdit {
          RepositoryGroupCreateButton { store.send(.groupCreation(.request())) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
    }
  }
}

/// Refresh Worktrees on the Mac.
private struct RemoteSidebarRefreshButton: View {
  let isBusy: Bool
  let action: () -> Void

  var body: some View {
    HStack {
      Button(action: action) {
        Label("Refresh Worktrees", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.borderless)
      .disabled(isBusy)
      .help("Refresh Worktrees: the Mac reads its repositories again")
      if isBusy {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Refreshing worktrees")
      }
    }
  }
}
