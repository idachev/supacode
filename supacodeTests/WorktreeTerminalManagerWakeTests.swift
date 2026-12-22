import ComposableArchitecture
import Dependencies
import DependenciesTestSupport
import Foundation
import IdentifiedCollections
import SupacodeSettingsFeature
import SupacodeSettingsShared
import Testing

@testable import supacode

/// `.wakeTabInBackground` creates the worktree's host first (as `splitPane`
/// does), then routes `.wakeTab` to that layout, which provisions the tab's
/// content as `.restored`; a tab that is gone sends nothing.
@MainActor
struct WorktreeTerminalManagerWakeTests {
  private struct Harness {
    let manager: WorktreeTerminalManager
    let store: Store<AppFeature.State, AppFeature.Action>
    let worktree: Worktree
    let tab: TabItem
    let requests: LockIsolated<[ContentRequest]>
    let killed: AsyncStream<String>
  }

  /// A hydrated layout of a never-opened worktree (no host yet), with one
  /// terminal tab, and a factory that records each request.
  private func makeHarness(isArchived: Bool = false) -> Harness {
    let path = "/tmp/repo/wt-background-wake"
    let worktree = Worktree(
      id: WorktreeID(path),
      name: "wt-background-wake",
      detail: "detail",
      workingDirectory: URL(fileURLWithPath: path),
      repositoryRootURL: URL(fileURLWithPath: "/tmp/repo")
    )
    let paneID = PaneID()
    let tab = TabItem(
      id: TabID(),
      title: "Agent",
      content: ContentSnapshot(id: ContentID(), state: .terminal(TerminalContentState(workingDirectory: nil)))
    )
    let layout = PaneLayout(
      tree: SplitTree(view: paneID),
      panes: [Pane(id: paneID, tabs: [tab], selectedTabID: tab.id)],
      focusedPaneID: paneID
    )
    let (killed, killSignal) = AsyncStream<String>.makeStream()
    let manager = withDependencies {
      $0.settingsFileStorage = .inMemory()
      $0.defaultAppStorage = .inMemory
      $0.zmxClient = ZmxClient(
        executableURL: { nil },
        isBundled: { true },
        killSession: { killSignal.yield($0) },
        killRemoteSession: { _, _ in },
        listSessionsWithClients: { [] }
      )
    } operation: {
      WorktreeTerminalManager(runtime: GhosttyRuntime())
    }
    let repository = Repository(
      id: RepositoryID("/tmp/repo"),
      rootURL: URL(fileURLWithPath: "/tmp/repo"),
      name: "repo",
      worktrees: [worktree]
    )
    var state = AppFeature.State(
      repositories: RepositoriesFeature.State(reconciledRepositories: [repository]),
      settings: SettingsFeature.State())
    if isArchived {
      state.repositories.$sidebar.withLock {
        $0.insert(worktree: worktree.id, in: repository.id, bucket: .archived, item: .init(archivedAt: Date()))
      }
    }
    state.terminals.layouts = [LayoutFeature.State(id: worktree.id, layout: layout)]
    let requests = LockIsolated<[ContentRequest]>([])
    let store = Store(initialState: state) {
      AppFeature()
    } withDependencies: {
      $0.uuid = .incrementing
      $0.contentRuntime = ContentRuntime()
      $0[LayoutContentFactory.self] = LayoutContentFactory { request in
        requests.withValue { $0.append(request) }
        return InertTabContent(id: request.contentID, state: request.content)
      }
      $0[ContentSessionKiller.self] = ContentSessionKiller(kill: { _, _ in })
    }
    manager.appStore = store
    return Harness(manager: manager, store: store, worktree: worktree, tab: tab, requests: requests, killed: killed)
  }

  @Test(.dependencies) func wakeCreatesTheHostAndProvisionsTheTab() {
    let harness = makeHarness()
    #expect(harness.manager.hostIfExists(for: harness.worktree.id) == nil)

    harness.manager.handleCommand(.wakeTabInBackground(harness.worktree, tabID: harness.tab.id))

    #expect(harness.manager.hostIfExists(for: harness.worktree.id) != nil)
    #expect(harness.requests.value.count == 1)
    #expect(harness.requests.value.first?.origin == .restored)
    #expect(harness.requests.value.first?.contentID == harness.tab.content.id)
    #expect(harness.requests.value.first?.tabID == harness.tab.id)
  }

  @Test(.dependencies) func goneTabSendsNoWake() {
    let harness = makeHarness()

    harness.manager.handleCommand(.wakeTabInBackground(harness.worktree, tabID: TabID()))

    #expect(harness.requests.value.isEmpty)
  }

  @Test(.dependencies) func runningSessionOfAnUnopenedWorktreeIsWatched() {
    let harness = makeHarness()
    let contentID = harness.tab.content.id.rawValue

    harness.manager.applySessionReadings([contentID: .unavailable])
    #expect(harness.manager.hostIfExists(for: harness.worktree.id) == nil)

    harness.manager.applySessionReadings([contentID: .prompt])
    let host = harness.manager.hostIfExists(for: harness.worktree.id)
    #expect(host?.watchedDormantSurfaceIDsForTesting == [contentID])
    #expect(host?.currentProjection().hasRunningCommand == false)
    #expect(harness.requests.value.isEmpty, "watching must not start the terminal")
  }

  @Test(.dependencies) func archivedWorktreeGetsNoHost() {
    let harness = makeHarness(isArchived: true)

    harness.manager.applySessionReadings([harness.tab.content.id.rawValue: .prompt])

    #expect(harness.manager.hostIfExists(for: harness.worktree.id) == nil)
  }

  @Test(.dependencies) func commandCountsAfterTwoPollsAndStopsAtThePrompt() {
    let harness = makeHarness()
    let contentID = harness.tab.content.id.rawValue
    func poll(_ reading: TerminalSessionReading) -> Bool? {
      harness.manager.applySessionReadings([contentID: reading])
      return harness.manager.hostIfExists(for: harness.worktree.id)?.currentProjection().hasRunningCommand
    }

    #expect(poll(.command(group: 20)) == false)
    #expect(poll(.command(group: 21)) == false, "two short commands are not one long command")
    #expect(poll(.command(group: 21)) == true)
    #expect(poll(.prompt) == false)
  }

  @Test(.dependencies, arguments: [TerminalSessionReading.command(group: 20), .prompt, .unavailable])
  func vanishedWorktreeKeepsItsSessions(reading: TerminalSessionReading) {
    let harness = makeHarness()
    _ = harness.manager.host(for: harness.worktree)
    harness.manager.applySessionReadings([harness.tab.content.id.rawValue: reading])

    harness.manager.handleCommand(.prune(keeping: [], protectingRepositoryIDs: []))

    #expect(harness.manager.hostIfExists(for: harness.worktree.id) != nil)
    #expect(harness.store.withState { $0.terminals.layouts[id: harness.worktree.id] } != nil)
  }

  @Test(.dependencies) func returnedWorktreeGetsItsStateAgain() async {
    let harness = makeHarness()
    let contentID = harness.tab.content.id.rawValue
    var events = harness.manager.eventStream().makeAsyncIterator()
    harness.manager.handleCommand(.prune(keeping: [harness.worktree.id], protectingRepositoryIDs: []))
    harness.manager.applySessionReadings([contentID: .command(group: 20)])
    harness.manager.applySessionReadings([contentID: .command(group: 20)])

    harness.manager.handleCommand(.prune(keeping: [], protectingRepositoryIDs: []))
    harness.manager.handleCommand(.prune(keeping: [harness.worktree.id], protectingRepositoryIDs: []))
    harness.manager.handleCommand(.setNotificationsEnabled(false))

    var runningStates: [Bool] = []
    while runningStates.count < 3, let event = await events.next() {
      if case .worktreeProjectionChanged(_, let projection) = event {
        runningStates.append(projection.hasRunningCommand)
      }
    }
    #expect(runningStates == [false, true, true])
  }

  @Test(.dependencies) func removingTheRepositoryEndsItsSessions() async {
    let harness = makeHarness()
    let host = harness.manager.host(for: harness.worktree)

    harness.manager.handleCommand(.endRepositorySessions([RepositoryID("/tmp/other")]))
    #expect(harness.manager.hostIfExists(for: harness.worktree.id) != nil)

    harness.manager.handleCommand(.endRepositorySessions([host.repositoryID]))
    #expect(harness.manager.hostIfExists(for: harness.worktree.id) == nil)
    var killed = harness.killed.makeAsyncIterator()
    #expect(await killed.next() == ZmxSessionID.make(surfaceID: harness.tab.content.id.rawValue))
  }

  @Test(.dependencies) func archivingEndsAWorkingSession() async {
    let harness = makeHarness(isArchived: true)
    let contentID = harness.tab.content.id.rawValue
    _ = harness.manager.host(for: harness.worktree)

    harness.manager.handleCommand(.prune(keeping: [], protectingRepositoryIDs: []))

    #expect(harness.manager.hostIfExists(for: harness.worktree.id) == nil)
    var killed = harness.killed.makeAsyncIterator()
    #expect(await killed.next() == ZmxSessionID.make(surfaceID: contentID))
  }
}
