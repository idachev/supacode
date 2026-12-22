import AppKit

/// A tab's live content: stable identity, a renderer once the session has
/// started, and enough recorded state to snapshot across hibernation.
@MainActor
protocol TabContent: AnyObject {
  var id: ContentID { get }
  var kind: ContentKind { get }
  /// The hosted view; nil until the session starts and while hibernated.
  var renderer: NSView? { get }
  /// Whether closing now would interrupt real work (a terminal's foreground
  /// process); drives the busy-gated close confirmation.
  var isBusy: Bool { get }
  /// Whether the renderer can be torn down with the session surviving (a
  /// terminal whose process lives in zmx).
  var isHibernatable: Bool { get }
  /// Spawns the session eagerly at an explicit geometry; a second call while
  /// the renderer is alive is a no-op.
  func startSession(at geometry: ContentGeometry)
  /// Whether the last `startSession` could not bring a session up, so the
  /// content must not be listed as a live tab.
  var sessionFailedToStart: Bool { get }
  /// Tears down the renderer while the underlying session lives on, recording
  /// whatever the content needs to restore.
  func hibernate()
  /// Releases the renderer and its live resources immediately on discard, so
  /// teardown runs at a deterministic point instead of a later dealloc.
  func tearDown()
  /// Live, observable chrome for the tab strip; nil renders a bare tab.
  var chrome: (any TabChrome)? { get }
  /// Live, observable toolbar docked at the top of the content region; nil
  /// docks nothing.
  var toolbar: (any TabContentToolbar)? { get }
  /// The current persistable state, including restoration data.
  func snapshot() -> ContentSnapshot
}

extension TabContent {
  // Most content is never busy; terminals override with their process state.
  var isBusy: Bool { false }
  // Hibernation is opt-in: only content whose session outlives the renderer
  // may claim it.
  var isHibernatable: Bool { false }
  // Only content that spawns something can fail to spawn it.
  var sessionFailedToStart: Bool { false }
  // Renderless content has nothing to release.
  func tearDown() {}
  // Chrome is opt-in per content kind.
  var chrome: (any TabChrome)? { nil }
  // A docked toolbar is opt-in per content kind.
  var toolbar: (any TabContentToolbar)? { nil }
}

/// Where in the layout a content is being created; a runtime hint for the
/// factory (terminals map it to Ghostty's surface context), never persisted.
nonisolated enum ContentOrigin: Equatable, Sendable {
  /// The first content of an empty layout.
  case first
  /// A tab added to an existing pane.
  case tab
  /// The initial tab of a freshly split pane.
  case split
  /// Content rebuilt from persisted state after a relaunch.
  case restored
}

/// Everything the factory needs to build one tab's content, kind and all.
nonisolated struct ContentRequest: Equatable, Sendable {
  var worktreeID: Worktree.ID
  var tabID: TabID
  var contentID: ContentID
  var content: ContentState
  var origin: ContentOrigin
  /// Source content whose live session seeds inheritable config (cwd, font).
  var inheritedFrom: ContentID?

  init(
    worktreeID: Worktree.ID,
    tabID: TabID,
    contentID: ContentID,
    content: ContentState,
    origin: ContentOrigin,
    inheritedFrom: ContentID? = nil
  ) {
    self.worktreeID = worktreeID
    self.tabID = tabID
    self.contentID = contentID
    self.content = content
    self.origin = origin
    self.inheritedFrom = inheritedFrom
  }
}

/// Renderless content that never starts a session; the fallback when a
/// factory cannot build the real thing, for any content kind.
@MainActor
final class InertTabContent: TabContent {
  let id: ContentID
  private let state: ContentState

  init(id: ContentID, state: ContentState) {
    self.id = id
    self.state = state
  }

  nonisolated deinit {}

  var kind: ContentKind { state.kind }

  var renderer: NSView? { nil }

  func startSession(at geometry: ContentGeometry) {}

  func hibernate() {}

  func snapshot() -> ContentSnapshot {
    ContentSnapshot(id: id, state: state)
  }
}

/// Terminal content backed by a Ghostty surface. The process itself lives in
/// zmx, so hibernation only drops the renderer, never the session.
@MainActor
final class TerminalContent: TabContent {
  let id: ContentID
  let kind: ContentKind = .terminal
  /// Instance-owned so badges, progress, and locks survive hibernation.
  let terminalChrome = TerminalTabChrome()
  /// Instance-owned so the docked find bar tracks this content's surface.
  private let searchToolbar: TerminalSearchToolbar

  var chrome: (any TabChrome)? { terminalChrome }
  var toolbar: (any TabContentToolbar)? { searchToolbar }

  /// Which spawn a `makeSurface` call is; one-shot inheritance (source cwd,
  /// font, split context) applies to the first only, never a re-wake.
  nonisolated enum SpawnPhase: Equatable, Sendable {
    case first
    case rewake
  }

  /// A constructed surface plus whether its process lives in zmx, which is
  /// what makes renderer teardown recoverable.
  nonisolated struct SpawnedSurface {
    let view: GhosttySurfaceView
    let usesZmx: Bool
  }

  // Surface construction needs heavy config owned elsewhere, so it is
  // injected; it receives the current recorded state so a wake replans from
  // the hibernation-recorded grid and cwd, not the creation-time seed.
  // Nil means Ghostty could not create a surface.
  private let makeSurface: (ContentGeometry, TerminalContentState, SpawnPhase) -> SpawnedSurface?
  // Latest recorded terminal state, so hibernated snapshots stay truthful.
  private var state: TerminalContentState
  private var surfaceView: GhosttySurfaceView?
  private var usesZmx = false
  private var hasSpawned = false
  private(set) var sessionFailedToStart = false
  /// The pinned grid, kept across hibernate and wake; nil when not pinned.
  private(set) var pinnedGrid: (columns: Int, rows: Int)?

  init(
    id: ContentID,
    makeSurface: @escaping (ContentGeometry, TerminalContentState, SpawnPhase) -> SpawnedSurface?,
    initialState: TerminalContentState
  ) {
    self.id = id
    self.makeSurface = makeSurface
    self.state = initialState
    self.searchToolbar = TerminalSearchToolbar(contentID: id)
    terminalChrome.hasAgentSession = initialState.agentSession != nil
  }

  nonisolated deinit {}

  var renderer: NSView? { surfaceView }

  /// The grid the terminal renders at now, else the one it was hibernated at;
  /// nil before the first surface reported a size. Remote access mirrors it so
  /// the phone renders the Mac's columns and rows instead of resizing the PTY.
  var gridSize: (columns: Int, rows: Int)? {
    guard let grid = surfaceView?.captureFrozenGrid() ?? state.frozenGrid,
      grid.columns > 0, grid.rows > 0
    else { return nil }
    return (grid.columns, grid.rows)
  }

  /// Caps the grid of a terminal the Mac has not shown yet (a tab the phone
  /// opened), or sets it to exactly that size when `exact`. Returns false
  /// while there is no live surface.
  func capUnmountedGrid(maxColumns: Int, maxRows: Int, exact: Bool = false) -> Bool {
    surfaceView?.capUnmountedGrid(maxColumns: maxColumns, maxRows: maxRows, exact: exact) ?? false
  }

  /// Sets the grid to exactly `columns` × `rows` for a remote client's
  /// `resize`; the Mac pane's size returns at its next layout change. Nil while
  /// there is no live surface (never started since launch, or hibernated): the
  /// caller wakes the tab and tries again.
  func applyRequestedGrid(columns: Int, rows: Int) -> GhosttySurfaceView.RequestedGridOutcome? {
    surfaceView?.applyRequestedGrid(columns: columns, rows: rows)
  }

  /// Holds exactly `columns` × `rows` on the surface until `unpinGrid()`, across
  /// pane layout changes, window moves and hibernate + wake (every surface
  /// `startSession` installs is pinned). Nil while there is no live surface:
  /// the pin is recorded and applied when one exists.
  func pinGrid(columns: Int, rows: Int) -> GhosttySurfaceView.RequestedGridOutcome? {
    pinnedGrid = (columns, rows)
    return surfaceView?.pinGrid(columns: columns, rows: rows)
  }

  /// Ends the pin; the surface returns to its pane's size. Without a pin it
  /// leaves the surface alone, so an ordinary hold keeps its grid.
  func unpinGrid() {
    guard pinnedGrid != nil else { return }
    pinnedGrid = nil
    surfaceView?.unpinGrid()
  }

  // Hibernated terminals have no live surface, so nothing is interruptible.
  // A locked tab (completed blocking script) parks its runner alive, so
  // Ghostty keeps reporting confirm-quit for work nothing can lose; the lock
  // is the gate, NOT Ghostty's read-only bit, which a user can toggle on a
  // genuinely busy terminal.
  var isBusy: Bool {
    guard let surfaceView, !terminalChrome.isReadOnly else { return false }
    return surfaceView.needsCloseConfirmation
  }

  // Only a zmx-backed live surface can drop its renderer and reattach.
  var isHibernatable: Bool { surfaceView != nil && usesZmx }

  func startSession(at geometry: ContentGeometry) {
    guard surfaceView == nil else { return }
    guard let spawned = makeSurface(geometry, state, hasSpawned ? .rewake : .first) else {
      sessionFailedToStart = true
      return
    }
    sessionFailedToStart = false
    surfaceView = spawned.view
    searchToolbar.surfaceView = spawned.view
    usesZmx = spawned.usesZmx
    hasSpawned = true
    // A wake creates a new surface; it takes the pin the old one had.
    if let pinnedGrid {
      _ = spawned.view.pinGrid(columns: pinnedGrid.columns, rows: pinnedGrid.rows)
    }
  }

  func hibernate() {
    guard let surfaceView else { return }
    state = recordedState(from: surfaceView)
    surfaceView.closeSurface()
    self.surfaceView = nil
    searchToolbar.surfaceView = nil
  }

  // Free the Ghostty surface at event time: deferring to the view's dealloc
  // would run it mid-render when SwiftUI drops the last reference.
  func tearDown() {
    surfaceView?.closeSurface()
    surfaceView = nil
    searchToolbar.surfaceView = nil
  }

  /// Folds an agent session change into the recorded state, so the next snapshot
  /// (live or hibernated) persists it. Returns whether the record changed.
  func applyAgentSession(_ update: AgentSessionUpdate) -> Bool {
    let next = AgentSessionRecord.applying(update, to: state.agentSession)
    guard next != state.agentSession else { return false }
    state = TerminalContentState(
      workingDirectory: state.workingDirectory,
      agents: state.agents,
      frozenGrid: state.frozenGrid,
      launch: state.launch,
      agentSession: next
    )
    terminalChrome.hasAgentSession = next != nil
    return true
  }

  func snapshot() -> ContentSnapshot {
    guard let surfaceView else {
      return ContentSnapshot(id: id, state: .terminal(state))
    }
    return ContentSnapshot(id: id, state: .terminal(recordedState(from: surfaceView)))
  }

  // Live values when the surface can report them, else the last recorded ones.
  private func recordedState(from surfaceView: GhosttySurfaceView) -> TerminalContentState {
    TerminalContentState(
      workingDirectory: surfaceView.bridge.state.pwd ?? state.workingDirectory,
      agents: state.agents,
      frozenGrid: surfaceView.captureFrozenGrid() ?? state.frozenGrid,
      launch: state.launch,
      agentSession: state.agentSession
    )
  }
}
