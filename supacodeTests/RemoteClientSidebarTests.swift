import Carbon.HIToolbox
import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

struct RemoteClientSidebarTests {
  typealias Model = RemoteSidebarModel

  // MARK: - Fixtures

  private static func worktree(
    _ id: String, name: String? = nil, branch: String? = nil, title: String? = nil, tabTitles: [String] = []
  ) -> RemoteClientWorktree {
    RemoteClientWorktree(
      id: id, name: name ?? id, branch: branch ?? "b-\(id)", status: "unpinned", title: title,
      tabs: tabTitles.enumerated().map { RemoteClientTab(id: "\(id)-t\($0.offset)", title: $0.element) })
  }

  private static func repo(
    _ id: String, name: String? = nil, worktrees: [RemoteClientWorktree], rowIds: [String]? = nil
  ) -> RemoteClientRepository {
    RemoteClientRepository(
      id: id, name: name ?? id, canCreateWorktree: true, worktrees: worktrees,
      rowIds: rowIds ?? worktrees.map(\.id))
  }

  private static func ids(_ sections: [Model.Section]) -> [String] { sections.map(\.id) }

  private static func grouped(_ sections: [Model.Section]) -> [String] {
    sections.compactMap {
      guard case .repository(let repository) = $0, repository.isGrouped else { return nil }
      return repository.id
    }
  }

  private static func rowIDs(_ sections: [Model.Section]) -> [[String]] {
    sections.map { $0.rows.map(\.id) }
  }

  /// Repos A (a1 main, a2 pinned, a3) and B (b1, b2 active) in a group, C (c1) ungrouped.
  private static let fullList = RemoteClientList(
    repos: [
      repo("A", worktrees: [worktree("a1"), worktree("a2"), worktree("a3")], rowIds: ["a1", "a3"]),
      repo("B", worktrees: [worktree("b1"), worktree("b2")], rowIds: ["b1"]),
      repo("C", worktrees: [worktree("c1")]),
    ],
    sections: [
      RemoteClientSection(kind: "active", title: "Active", worktreeIds: ["b2"]),
      RemoteClientSection(kind: "pinned", title: "Pinned", worktreeIds: ["a2"]),
      RemoteClientSection(kind: "group", title: "Work", collapsed: true, repositoryIds: ["A", "B"]),
      RemoteClientSection(kind: "repository", repositoryId: "C"),
    ])

  // MARK: - Tests

  @Test func sectionsFollowTheHostsOrder() {
    let sections = Model.sections(Self.fullList, filter: "")
    #expect(
      Self.ids(sections) == [
        "highlight:active", "highlight:pinned", "group:Work|A,B", "repository:A", "repository:B", "repository:C",
      ])
    // A host without sidebar edits: a plain header, always expanded.
    #expect(sections[2] == .plainGroup(title: "Work", count: 2, memberIDs: ["A", "B"]))
    #expect(Self.grouped(sections) == ["A", "B"])
    #expect(sections[0] == .highlight(kind: "active", title: "Active", rows: sections[0].rows))
  }

  @Test func repositoryRowsComeFromRowIdsWithoutHoistedOnes() {
    let sections = Model.sections(Self.fullList, filter: "")
    #expect(Self.rowIDs(sections) == [["b2"], ["a2"], [], ["a1", "a3"], ["b1"], ["c1"]])
    let row = sections[1].rows[0]
    #expect(row.repositoryID == "A")
    #expect(row.repositoryName == "A")
    #expect(row.name == "a2")
    #expect(row.branch == "b-a2")
    #expect(row.status == "unpinned")
  }

  @Test func aPendingRowIdThatDoesNotResolveIsSkipped() {
    var list = Self.fullList
    list.repos[2].rowIds = ["pending:x", "c1"]
    list.sections[0].worktreeIds = ["pending:y", "b2"]
    let sections = Model.sections(list, filter: "")
    #expect(Self.rowIDs(sections) == [["b2"], ["a2"], [], ["a1", "a3"], ["b1"], ["c1"]])
  }

  @Test func loadFailuresBecomeSections() {
    var list = Self.fullList
    list.loadFailures = [RemoteClientLoadFailure(repositoryId: "D", message: "not a git repository")]
    let sections = Model.sections(list, filter: "")
    #expect(sections.last == .loadFailure(repositoryID: "D", message: "not a git repository"))
    #expect(sections.count == 7)
  }

  @Test func theFilterMatchesRepoWorktreeBranchAndTabTitle() {
    let list = RemoteClientList(
      repos: [
        Self.repo("R1", name: "Supacode", worktrees: [Self.worktree("x1"), Self.worktree("x2")]),
        Self.repo(
          "R2", name: "other",
          worktrees: [
            Self.worktree("y1", name: "Feature-Login"),
            Self.worktree("y2", branch: "fix/LOGIN-crash"),
            Self.worktree("y3", tabTitles: ["zsh", "claude login"]),
            Self.worktree("y4", title: "Login page"),
            Self.worktree("y5"),
          ]),
        Self.repo("R3", name: "third", worktrees: [Self.worktree("z1")]),
      ],
      sections: [
        RemoteClientSection(kind: "repository", repositoryId: "R1"),
        RemoteClientSection(kind: "repository", repositoryId: "R2"),
        RemoteClientSection(kind: "repository", repositoryId: "R3"),
      ])
    // Worktree name, branch, tab title and title, case-insensitive; R1 and R3 have no match.
    let login = Model.sections(list, filter: "  login ")
    #expect(Self.ids(login) == ["repository:R2"])
    #expect(Self.rowIDs(login) == [["y1", "y2", "y3", "y4"]])
    // A repository name keeps all its rows.
    let repoName = Model.sections(list, filter: "SUPA")
    #expect(Self.rowIDs(repoName) == [["x1", "x2"]])
    // No filter: every repository, an empty one included.
    var withEmpty = list
    withEmpty.repos[2].rowIds = []
    #expect(Self.rowIDs(Model.sections(withEmpty, filter: "")) == [["x1", "x2"], ["y1", "y2", "y3", "y4", "y5"], []])
  }

  @Test func theFilterForgivesATypoLikeTheLocalSidebar() {
    let list = RemoteClientList(
      repos: [
        Self.repo("R1", name: "Supacode", worktrees: [Self.worktree("x1", branch: "feature/login")]),
        Self.repo("R2", name: "other", worktrees: [Self.worktree("y1", branch: "main")]),
      ],
      sections: [
        RemoteClientSection(kind: "repository", repositoryId: "R1"),
        RemoteClientSection(kind: "repository", repositoryId: "R2"),
      ])
    // Six letters allow two edits (`SidebarFilter`): a swap and a missing letter still match.
    #expect(Self.rowIDs(Model.sections(list, filter: "suapcde")) == [["x1"]])
    #expect(Self.rowIDs(Model.sections(list, filter: "featrue")) == [["x1"]])
    // Three letters must match exactly.
    #expect(Model.sections(list, filter: "lgn").isEmpty)
  }

  @Test func anUnknownSectionKindIsSkipped() {
    var list = Self.fullList
    list.sections.insert(RemoteClientSection(kind: "future", title: "Later", worktreeIds: ["a1"]), at: 1)
    let sections = Model.sections(list, filter: "")
    #expect(Self.ids(sections) == Self.ids(Model.sections(Self.fullList, filter: "")))
  }

  @Test func aListWithoutSectionsShowsEveryRepository() {
    let list = RemoteClientList(repos: [Self.repo("A", worktrees: [Self.worktree("a1")], rowIds: [])])
    #expect(Self.rowIDs(Model.sections(list, filter: "")) == [["a1"]])
  }

  @Test func aGroupKeepsItsIdWhileTheFilterDropsMembers() {
    let unfiltered = Model.sections(Self.fullList, filter: "")
    // `a1` is only in repository A: B drops out of the group, the group stays.
    let filtered = Model.sections(Self.fullList, filter: "a1")
    #expect(Self.grouped(filtered) == ["A"])
    #expect(filtered.first { $0.id.hasPrefix("group:") }?.id == unfiltered.first { $0.id.hasPrefix("group:") }?.id)
  }

  @Test func twoGroupsWithOneTitleHaveDifferentIds() {
    var list = Self.fullList
    list.sections = [
      RemoteClientSection(kind: "group", title: "Work", repositoryIds: ["A"]),
      RemoteClientSection(kind: "group", title: "Work", repositoryIds: ["B"]),
    ]
    #expect(
      Self.ids(Model.sections(list, filter: "")) == [
        "group:Work|A", "repository:A", "group:Work|B", "repository:B",
      ])
    // The filter drops A's rows: the second keeps its own id, the first is gone.
    #expect(Self.ids(Model.sections(list, filter: "b1")) == ["group:Work|B", "repository:B"])
  }

  // MARK: - Groups and moves

  private static let work = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
  private static let play = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!

  /// `fullList` from a host with sidebar edits: Work (A, B), an empty Play, then C and D.
  private static func editable(collapsed: Bool = false) -> RemoteClientList {
    var list = fullList
    list.canEditSidebar = true
    list.canReorderRepositories = true
    list.repos.append(repo("D", worktrees: [worktree("d1")]))
    list.sections = [
      RemoteClientSection(
        kind: "group", groupId: work.uuidString, title: "Work", collapsed: collapsed, repositoryIds: ["A", "B"]),
      RemoteClientSection(
        kind: "group", groupId: play.uuidString, title: "Play", collapsed: false, repositoryIds: []),
      RemoteClientSection(kind: "repository", repositoryId: "C"),
      RemoteClientSection(kind: "repository", repositoryId: "D"),
    ]
    return list
  }

  @Test func aGroupShowsAsOnTheMacUntilTheUserChoosesHere() {
    let workID = "group:\(Self.work.uuidString)"
    let playID = "group:\(Self.play.uuidString)"
    let open = [workID, "repository:A", "repository:B", playID, "repository:C", "repository:D"]
    let closed = [workID, playID, "repository:C", "repository:D"]
    #expect(Self.ids(Model.sections(Self.editable(), filter: "")) == open)
    let collapsed = Self.editable(collapsed: true)
    #expect(Self.ids(Model.sections(collapsed, filter: "")) == closed)
    #expect(Self.ids(Model.sections(collapsed, filter: "", expansion: [Self.work: true])) == open)
    #expect(Self.ids(Model.sections(Self.editable(), filter: "", expansion: [Self.work: false])) == closed)
    // A match inside a collapsed group shows.
    #expect(Self.ids(Model.sections(collapsed, filter: "a1")) == [workID, "repository:A"])
    #expect(Model.groups(collapsed).map(\.name) == ["Work", "Play"])
    #expect(Model.groups(Self.fullList).isEmpty)
  }

  @Test func aDraggedSectionGoesWhereTheLocalSidebarWouldPutIt() {
    // 0 Work, 1 A, 2 B, 3 Play, 4 C, 5 D
    func move(_ source: Int, _ destination: Int, reorder: Bool = true) -> RemoteSidebarEdit? {
      var list = Self.editable()
      list.canReorderRepositories = reorder
      return Model.sectionMove(Model.sections(list, filter: ""), offsets: [source], destination: destination)
    }
    #expect(move(3, 0) == .moveGroup(Self.play, before: Self.work))
    #expect(move(0, 6) == .moveGroup(Self.work, before: nil))
    #expect(move(4, 1) == .moveRepository("C", target: "A", after: false))
    // Under the last member, above the next header: still in Work.
    #expect(move(4, 3) == .moveRepository("C", target: "B", after: true))
    #expect(move(4, 6) == .moveRepository("C", target: "D", after: true))
    #expect(move(4, 4) == nil)
    #expect(move(4, 1, reorder: false) == nil)
    // Groups have their own order, which sorting repositories by name does not touch.
    #expect(move(3, 0, reorder: false) == .moveGroup(Self.play, before: Self.work))
    #expect(move(9, 0) == nil)
  }

  @Test func rowsMoveOnlyInsideTheirRun() {
    func row(_ id: String, _ status: String) -> RemoteClientWorktree {
      var worktree = Self.worktree(id)
      worktree.status = status
      return worktree
    }
    var repository = Self.repo(
      "R",
      worktrees: [
        row("m", "main"), row("p1", "pinned"), row("p2", "pinned"), row("u1", "unpinned"), row("u2", "unpinned"),
        row("u3", "unpinned"),
      ])
    func runs(_ repository: RemoteClientRepository, filter: String = "") -> [Model.RowRun] {
      guard case .repository(let shown) = Model.sections(RemoteClientList(repos: [repository]), filter: filter).first
      else { return [] }
      return shown.runs
    }
    #expect(runs(repository).allSatisfy { !$0.isReorderable })
    repository.canReorderWorktrees = true
    let shown = runs(repository)
    #expect(shown.map { $0.rows.map(\.id) } == [["m"], ["p1", "p2"], ["u1", "u2", "u3"]])
    #expect(shown.map(\.isReorderable) == [false, true, true])
    #expect(Model.rowMove(shown[2], offsets: [2], destination: 0) == .moveWorktree("u3", before: "u1"))
    #expect(Model.rowMove(shown[2], offsets: [0], destination: 3) == .moveWorktree("u1", before: nil))
    #expect(Model.rowMove(shown[2], offsets: [1], destination: 2) == nil)
    #expect(Model.rowMove(shown[0], offsets: [0], destination: 0) == nil)
    // Hidden rows would make a drop position ambiguous.
    #expect(runs(repository, filter: "b-").allSatisfy { !$0.isReorderable })
  }

  // MARK: - Shortcut hints (НП4)

  @Test func eachRowShowsTheSelectWorktreeChordThatPicksIt() {
    var state = RemoteClientFeature.State()
    state.sidebarSections = Model.sections(Self.fullList, filter: "")
    let rows = state.sidebarRowIDs
    #expect(rows == ["b2", "a2", "a1", "a3", "b1", "c1"])

    let hints = Model.shortcutHints(rowIDs: rows, overrides: [:])
    // Row N is what `selectWorktree(slot: N)` picks, so it shows ⌃(N+1).
    for (slot, id) in rows.enumerated() {
      #expect(hints[id] == "⌃\(slot + 1)")
    }
  }

  @Test func onlyTheFirstNineRowsHintAndOverridesApply() {
    let rows = (1...11).map { "w\($0)" }
    let hints = Model.shortcutHints(
      rowIDs: rows,
      overrides: [
        .selectWorktree(1): AppShortcutOverride(keyCode: UInt16(kVK_ANSI_1), modifiers: .command),
        .selectWorktree(2): .disabled,
      ])
    #expect(hints["w1"] == "⌘1")
    #expect(hints["w2"] == nil)
    #expect(hints["w3"] == "⌃3")
    #expect(hints["w9"] == "⌃9")
    #expect(hints["w10"] == nil)
    #expect(hints["w11"] == nil)
  }

  @Test func aRowListedTwiceKeepsItsFirstChord() {
    let hints = Model.shortcutHints(rowIDs: ["x", "y", "x"], overrides: [:])
    #expect(hints == ["x": "⌃1", "y": "⌃2"])
  }
}
