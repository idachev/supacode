import Clocks
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import IdentifiedCollections
import Sharing
import SupacodeSettingsShared
import Testing

@testable import supacode

/// The sidebar edits (`RemoteSidebarEdit`): the wire format both ends share, and a router on the
/// real repositories reducer, so each edit ends where the Mac's own sidebar would put it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemoteAccessSidebarEditTests {
  private nonisolated static let groupA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
  private nonisolated static let groupB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
  private nonisolated static let repoIDs = ["/tmp/edit-a", "/tmp/edit-b", "/tmp/edit-c"]

  // MARK: - Wire format

  private nonisolated static let everyEdit: [RemoteSidebarEdit] = [
    .newGroup(name: "Work", repositoryID: nil), .newGroup(name: "Work", repositoryID: "/r"),
    .renameGroup(groupA, name: "Play"), .deleteGroup(groupA),
    .moveGroup(groupA, before: groupB), .moveGroup(groupA, before: nil), .fillGroup(groupA),
    .assignRepository("/r", groupID: groupA), .assignRepository("/r", groupID: nil),
    .moveRepository("/r", target: "/s", after: true), .moveRepository("/r", target: "/s", after: false),
    .pinWorktree("/w"), .unpinWorktree("/w"),
    .moveWorktree("/w", before: "/x"), .moveWorktree("/w", before: nil),
  ]

  private static func resolve(_ json: String) throws -> Result<RemoteSidebarEdit, RemoteSidebarEditRejection> {
    let message = try #require(RemoteJSON.decodeInbound(Data(json.utf8)))
    let type = try #require(RemoteSidebarEdit.MessageType(rawValue: message.t))
    return RemoteSidebarEdit.resolve(type, message)
  }

  @Test(arguments: everyEdit)
  func whatTheClientWritesTheHostReads(edit: RemoteSidebarEdit) throws {
    var object = edit.fields
    object["t"] = edit.type.rawValue
    let json = try #require(String(bytes: JSONEncoder().encode(object), encoding: .utf8))
    #expect(try Self.resolve(json) == .success(edit))
  }

  @Test func everyMessageTypeHasAnEdit() {
    #expect(Set(Self.everyEdit.map(\.type)) == Set(RemoteSidebarEdit.MessageType.allCases))
  }

  @Test(arguments: [
    (#"{"t":"group.new","name":"  "}"#, RemoteSidebarEditRejection.missingName),
    (#"{"t":"group.new","name":"x","repositoryId":7}"#, .unknownRepository),
    (#"{"t":"group.rename","groupId":"nope","name":"x"}"#, .unknownGroup),
    (#"{"t":"group.delete"}"#, .unknownGroup),
    // A malformed group never reads as "no group", which would ungroup the repository.
    (#"{"t":"repository.group","repositoryId":"/r","groupId":7}"#, .unknownGroup),
    (#"{"t":"repository.group","repositoryId":"/r","groupId":""}"#, .unknownGroup),
    (#"{"t":"repository.move","repositoryId":"/r","position":"after"}"#, .unknownRepository),
    (#"{"t":"repository.move","repositoryId":"/r","targetId":"/s"}"#, .badPosition),
    (#"{"t":"worktree.pin"}"#, .unknownWorktree),
    (#"{"t":"worktree.move","worktreeId":"/w","targetId":7}"#, .unknownWorktree),
  ])
  func aBadFieldIsRefused(json: String, rejection: RemoteSidebarEditRejection) throws {
    #expect(try Self.resolve(json) == .failure(rejection))
  }

  @Test func rejectionsHaveTheProtocolsCodes() {
    #expect(RemoteSidebarEditRejection.unknownGroup.code == "group_invalid")
    #expect(RemoteSidebarEditRejection.unknownRepository.code == "repository_invalid")
    #expect(RemoteSidebarEditRejection.repositoriesSorted.code == "repository_unsupported")
    #expect(RemoteSidebarEditRejection.unknownWorktree.code == "worktree_invalid")
    #expect(RemoteSidebarEditRejection.worktreesNested.code == "worktree_unsupported")
  }

  // MARK: - On the Mac

  /// Three repositories; the first has a main worktree and five others: p1 and p2 pinned, then
  /// u1, u2 and u3. Groups: Work with the first two repositories, then an empty Play.
  private struct Host {
    let router: RemoteHostRouter
    let store: StoreOf<AppFeature>
    let terminalManager: WorktreeTerminalManager
    let phone: RemoteFrameLog

    @MainActor
    init(collapsed: Bool = false, nested: Bool = false, sort: SidebarSectionSort = .manual) {
      @Shared(.settingsFile) var settings
      @Shared(.sidebarSectionSort) var sectionSort: SidebarSectionSort
      @Shared(.sidebarNestWorktreesByBranch) var nestWorktrees: Bool
      @Shared(.sidebarGroupPinnedRows) var groupPinnedRows: Bool
      $sectionSort.withLock { $0 = sort }
      $nestWorktrees.withLock { $0 = nested }
      $groupPinnedRows.withLock { $0 = false }
      let ids = RemoteAccessSidebarEditTests.repoIDs
      $settings.withLock {
        $0.repositoryGroups = [
          RepositoryGroup(id: groupA, name: "Work", repositoryIDs: [ids[0], ids[1]], sidebarCollapsed: collapsed),
          RepositoryGroup(id: groupB, name: "Play"),
        ]
      }
      let repositories = ids.map(Self.repository)
      var state = RepositoriesFeature.State(reconciledRepositories: repositories)
      state.isInitialLoadComplete = true
      let store: StoreOf<AppFeature> = Store(initialState: AppFeature.State(repositories: state)) {
        Scope(state: \.repositories, action: \.repositories) { RepositoriesFeature() }
      } withDependencies: {
        $0.analyticsClient.capture = { _, _ in }
      }
      for name in ["p2", "p1"] { store.send(.repositories(.pinWorktree(WorktreeID("\(ids[0])/\(name)")))) }
      for name in ["u3", "u2", "u1"] { store.send(.repositories(.unpinWorktree(WorktreeID("\(ids[0])/\(name)")))) }
      self.store = store
      terminalManager = WorktreeTerminalManager(runtime: GhosttyRuntime())
      router = RemoteHostRouter(
        source: RemoteSnapshotSource(store: store, terminalManager: terminalManager), hostName: "Mac", hostID: nil,
        appLabel: nil, clock: TestClock())
      phone = RemoteRouterTestSupport.openPhone("c1", on: router)
    }

    private static func repository(_ id: String) -> Repository {
      let root = URL(fileURLWithPath: id)
      let names = id == repoIDs[0] ? ["p1", "p2", "u1", "u2", "u3"] : []
      let main = Worktree(
        id: WorktreeID(id), name: "main", detail: "", workingDirectory: root, repositoryRootURL: root)
      let others = names.map { name in
        Worktree(
          id: WorktreeID("\(id)/\(name)"), name: name, detail: "",
          workingDirectory: root.appending(path: name), repositoryRootURL: root)
      }
      return Repository(
        id: RepositoryID(id), rootURL: root, name: root.lastPathComponent,
        worktrees: IdentifiedArray(uniqueElements: [main] + others))
    }

    /// Sends the edit and returns the one frame that answers it.
    @MainActor
    func edit(_ edit: RemoteSidebarEdit) throws -> [String: Any] {
      var object: [String: Any] = edit.fields
      object["t"] = edit.type.rawValue
      object["id"] = 7
      let before = phone.messages.count
      router.receiveDirect(connID: "c1", json: try JSONSerialization.data(withJSONObject: object))
      #expect(phone.messages.count == before + 1)
      let reply = try #require(phone.messages.last)
      #expect(reply["id"] as? Int == 7)
      return reply
    }

    /// `Work: edit-a edit-b | Play: | edit-c`, read from a `list` frame.
    func arrangement(_ list: [String: Any]) throws -> String {
      let sections = try #require(list["sections"] as? [[String: Any]])
      func name(_ id: String) -> String { URL(fileURLWithPath: id).lastPathComponent }
      return sections.compactMap { section -> String? in
        switch section["kind"] as? String {
        case "group":
          let members = (section["repositoryIds"] as? [String] ?? []).map(name)
          return (["\(section["title"] ?? ""):"] + members).joined(separator: " ")
        case "repository": return (section["repositoryId"] as? String).map(name)
        default: return nil
        }
      }.joined(separator: " | ")
    }

    /// The first repository's worktree names in sidebar order.
    func rows(_ list: [String: Any]) throws -> [String] {
      let repos = try #require(list["repos"] as? [[String: Any]])
      let first = try #require(repos.first { $0["id"] as? String == RemoteAccessSidebarEditTests.repoIDs[0] })
      return (first["rowIds"] as? [String] ?? []).map { URL(fileURLWithPath: $0).lastPathComponent }
    }
  }

  @Test(.dependencies) func theListTellsWhatCanBeEdited() throws {
    let host = Host()
    host.router.receiveDirect(connID: "c1", json: Data(#"{"t":"list","id":1}"#.utf8))
    let list = try #require(host.phone.messages.last)
    #expect(list["canEditSidebar"] as? Bool == true)
    #expect(list["canReorderRepositories"] as? Bool == true)
    #expect(try host.arrangement(list) == "Work: edit-a edit-b | Play: | edit-c")
    #expect(try host.rows(list) == ["edit-a", "p1", "p2", "u1", "u2", "u3"])
    let sections = try #require(list["sections"] as? [[String: Any]])
    #expect(sections.first?["groupId"] as? String == Self.groupA.uuidString)
    let repo = try #require((list["repos"] as? [[String: Any]])?.first)
    #expect(repo["canReorderWorktrees"] as? Bool == true)
    #expect(repo["isFolder"] as? Bool == false)
    let worktrees = try #require(repo["worktrees"] as? [[String: Any]])
    #expect(worktrees.filter { $0["pinned"] as? Bool == true }.compactMap { $0["name"] as? String } == ["p1", "p2"])
  }

  @Test(.dependencies) func theWindowReadsWhatTheMacSends() throws {
    let host = Host(collapsed: true)
    host.router.receiveDirect(connID: "c1", json: Data(#"{"t":"list","id":1}"#.utf8))
    let frame = try #require(host.phone.frames.value.last)
    guard case .list(let list)? = RemoteClientFrame.decode(frame) else {
      Issue.record("expected a list")
      return
    }
    #expect(list.canEditSidebar)
    #expect(list.canReorderRepositories)
    #expect(
      RemoteSidebarModel.groups(list) == [
        RepositoryGroup(
          id: Self.groupA, name: "Work", repositoryIDs: Set(Self.repoIDs.prefix(2)), sidebarCollapsed: true),
        RepositoryGroup(id: Self.groupB, name: "Play"),
      ])
    let sections = RemoteSidebarModel.sections(list, filter: "", expansion: [Self.groupA: true])
    let rows = sections.flatMap(\.rows)
    #expect(rows.filter(\.isPinned).map(\.name) == ["p1", "p2"])
    #expect(rows.allSatisfy { $0.canPin && !$0.isFolder })
    guard case .repository(let first) = sections[1] else {
      Issue.record("expected the first repository under its group")
      return
    }
    #expect(first.runs.map(\.isReorderable) == [false, true, true])
  }

  @Test(.dependencies) func groupsAreMadeRenamedMovedAndDeleted() throws {
    let host = Host()
    @Shared(.settingsFile) var settings
    var list = try host.edit(.newGroup(name: "New", repositoryID: Self.repoIDs[2]))
    #expect(try host.arrangement(list) == "Work: edit-a edit-b | Play: | New: edit-c")
    list = try host.edit(.renameGroup(Self.groupA, name: "Job"))
    #expect(try host.arrangement(list) == "Job: edit-a edit-b | Play: | New: edit-c")
    list = try host.edit(.moveGroup(Self.groupA, before: nil))
    #expect(try host.arrangement(list) == "Play: | New: edit-c | Job: edit-a edit-b")
    list = try host.edit(.moveGroup(Self.groupA, before: Self.groupB))
    #expect(try host.arrangement(list) == "Job: edit-a edit-b | Play: | New: edit-c")
    list = try host.edit(.deleteGroup(Self.groupA))
    #expect(try host.arrangement(list) == "Play: | New: edit-c | edit-a | edit-b")
    list = try host.edit(.fillGroup(Self.groupB))
    #expect(try host.arrangement(list) == "Play: edit-a edit-b edit-c | New:")
    #expect(settings.repositoryGroups.map(\.name) == ["Play", "New"])
  }

  @Test(.dependencies) func aNewGroupLeavesTheMacsOwnNamePromptAlone() throws {
    let host = Host()
    host.store.send(.repositories(.repositoryGroupCreation(.request())))
    host.store.send(.repositories(.repositoryGroupCreation(.nameChanged("typing"))))
    _ = try host.edit(.newGroup(name: "New", repositoryID: nil))
    #expect(host.store.withState { $0.repositories.repositoryGroupDraft?.name } == "typing")
  }

  /// A collapsed group has no member sections on the Mac: its order must still follow the drag.
  @Test(.dependencies, arguments: [false, true])
  func repositoriesMoveInsideAndBetweenGroups(collapsed: Bool) throws {
    let host = Host(collapsed: collapsed)
    let ids = Self.repoIDs
    var list = try host.edit(.moveRepository(ids[1], target: ids[0], after: false))
    #expect(try host.arrangement(list) == "Work: edit-b edit-a | Play: | edit-c")
    list = try host.edit(.moveRepository(ids[2], target: ids[1], after: true))
    #expect(try host.arrangement(list) == "Work: edit-b edit-c edit-a | Play:")
    list = try host.edit(.assignRepository(ids[2], groupID: Self.groupB))
    #expect(try host.arrangement(list) == "Work: edit-b edit-a | Play: edit-c")
    list = try host.edit(.assignRepository(ids[1], groupID: nil))
    #expect(try host.arrangement(list) == "Work: edit-a | Play: edit-c | edit-b")
  }

  @Test(.dependencies) func worktreesArePinnedUnpinnedAndMovedInTheirBucket() throws {
    let host = Host()
    func id(_ name: String) -> String { "\(Self.repoIDs[0])/\(name)" }
    var list = try host.edit(.moveWorktree(id("u3"), before: id("u1")))
    #expect(try host.rows(list) == ["edit-a", "p1", "p2", "u3", "u1", "u2"])
    list = try host.edit(.moveWorktree(id("u3"), before: nil))
    #expect(try host.rows(list) == ["edit-a", "p1", "p2", "u1", "u2", "u3"])
    list = try host.edit(.moveWorktree(id("p2"), before: id("p1")))
    #expect(try host.rows(list) == ["edit-a", "p2", "p1", "u1", "u2", "u3"])
    list = try host.edit(.pinWorktree(id("u2")))
    #expect(try host.rows(list) == ["edit-a", "u2", "p2", "p1", "u1", "u3"])
    list = try host.edit(.unpinWorktree(id("p1")))
    #expect(try host.rows(list) == ["edit-a", "u2", "p2", "p1", "u1", "u3"])
    let repo = try #require((list["repos"] as? [[String: Any]])?.first)
    let worktrees = try #require(repo["worktrees"] as? [[String: Any]])
    #expect(worktrees.filter { $0["pinned"] as? Bool == true }.compactMap { $0["name"] as? String } == ["u2", "p2"])
  }

  /// Another client may have done it already: the row keeps its place.
  @Test(.dependencies) func pinningAPinnedWorktreeLeavesTheOrder() throws {
    let host = Host()
    func id(_ name: String) -> String { "\(Self.repoIDs[0])/\(name)" }
    let order = ["edit-a", "p1", "p2", "u1", "u2", "u3"]
    var list = try host.edit(.pinWorktree(id("p2")))
    #expect(try host.rows(list) == order)
    list = try host.edit(.unpinWorktree(id("u3")))
    #expect(try host.rows(list) == order)
  }

  /// A window can expand a group the Mac has collapsed, so its rows must come in the same order.
  @Test(.dependencies) func aCollapsedGroupListsItsRowsAsAnExpandedOne() throws {
    let rows = try [false, true].map { collapsed in
      let host = Host(collapsed: collapsed, nested: true)
      for name in ["u1", "u3", "u2"] {
        // Out of branch order in the bucket, which nesting by branch sorts.
        host.store.send(.repositories(.pinWorktree(WorktreeID("\(Self.repoIDs[0])/\(name)"))))
      }
      host.router.receiveDirect(connID: "c1", json: Data(#"{"t":"list","id":1}"#.utf8))
      return try host.rows(try #require(host.phone.messages.last))
    }
    #expect(rows[0] == ["edit-a", "p1", "p2", "u1", "u2", "u3"])
    #expect(rows[1] == rows[0])
  }

  /// The main worktree sits in the pinned bucket but not in the order the move counts in.
  @Test(.dependencies) func aPinnedMainWorktreeDoesNotShiftTheMove() throws {
    let host = Host()
    func id(_ name: String) -> String { "\(Self.repoIDs[0])/\(name)" }
    var list = try host.edit(.pinWorktree(Self.repoIDs[0]))
    let repo = try #require((list["repos"] as? [[String: Any]])?.first)
    let main = try #require((repo["worktrees"] as? [[String: Any]])?.first)
    #expect(main["status"] as? String == "main")
    #expect(main["pinned"] as? Bool == true)
    list = try host.edit(.moveWorktree(id("p2"), before: id("p1")))
    #expect(try host.rows(list) == ["edit-a", "p2", "p1", "u1", "u2", "u3"])
  }

  @Test(.dependencies) func anEditTheMacWouldIgnoreIsRefusedAndChangesNothing() throws {
    let host = Host()
    func id(_ name: String) -> String { "\(Self.repoIDs[0])/\(name)" }
    let cases: [(RemoteSidebarEdit, RemoteSidebarEditRejection)] = [
      (.renameGroup(UUID(), name: "x"), .unknownGroup), (.moveGroup(Self.groupA, before: UUID()), .unknownGroup),
      (.newGroup(name: "x", repositoryID: "/gone"), .unknownRepository),
      (.assignRepository("/gone", groupID: Self.groupA), .unknownRepository),
      (.assignRepository(Self.repoIDs[0], groupID: UUID()), .unknownGroup),
      (.moveRepository(Self.repoIDs[0], target: "/gone", after: true), .unknownRepository),
      (.pinWorktree("/gone"), .unknownWorktree),
      (.moveWorktree(id("u1"), before: id("p1")), .worktreeCannotMoveThere),
      (.moveWorktree(Self.repoIDs[0], before: id("p1")), .worktreeCannotMoveThere),
    ]
    let before = host.store.withState { $0.repositories.sidebarStructure }
    for (edit, rejection) in cases {
      let reply = try host.edit(edit)
      #expect(reply["t"] as? String == "error")
      #expect(reply["code"] as? String == rejection.code)
      #expect(reply["message"] as? String == rejection.message)
    }
    #expect(host.store.withState { $0.repositories.sidebarStructure } == before)
  }

  @Test(.dependencies) func anOrderTheMacFixesCannotBeChanged() throws {
    let host = Host(nested: true, sort: .alphabetical)
    host.router.receiveDirect(connID: "c1", json: Data(#"{"t":"list","id":1}"#.utf8))
    let list = try #require(host.phone.messages.last)
    #expect(list["canReorderRepositories"] as? Bool == false)
    #expect((list["repos"] as? [[String: Any]])?.first?["canReorderWorktrees"] as? Bool == false)
    let repository = try host.edit(.moveRepository(Self.repoIDs[1], target: Self.repoIDs[0], after: false))
    #expect(repository["code"] as? String == "repository_unsupported")
    let worktree = try host.edit(.moveWorktree("\(Self.repoIDs[0])/u3", before: nil))
    #expect(worktree["code"] as? String == "worktree_unsupported")
  }
}
