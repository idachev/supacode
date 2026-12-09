import Clocks
import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

/// `exit` in a remote tab closes the tab: when an
/// attached stream sees its zmx session end and the session socket is gone, the router closes the
/// tab, as the Mac's own surface does for a tab it shows. A tab the Mac does not show (hibernated,
/// or not started since launch) has no surface to notice the end, so without this the next
/// `attach` woke it with a new shell.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemoteAccessSessionEndTests {
  private static func attach(_ contentID: UUID, id: Int) -> String {
    #"{"t":"attach","id":\#(id),"contentId":"\#(contentID.uuidString)","keep":true}"#
  }

  private static func listedContents(_ phone: RemoteFrameLog) -> [String] {
    guard let list = phone.messages(ofType: "list").last,
      let repos = list["repos"] as? [[String: Any]]
    else { return [] }
    return repos.flatMap { repo in
      (repo["worktrees"] as? [[String: Any]] ?? []).flatMap { worktree in
        (worktree["tabs"] as? [[String: Any]] ?? []).compactMap { $0["contentId"] as? String }
      }
    }
  }

  private func attached(_ harness: RemoteRouterHarness, _ phone: RemoteFrameLog, _ tab: UUID) async throws
    -> FakeRemoteStream
  {
    let count = phone.messages(ofType: "attached").count
    harness.send("phone-1", Self.attach(tab, id: count + 1))
    await RemoteRouterTestSupport.settle { phone.messages(ofType: "attached").count == count + 1 }
    return try #require(harness.streams(of: tab).last)
  }

  @Test func anEndedSessionWithoutItsSocketClosesTheTab() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone = harness.openPhone("phone-1")
    let tab = harness.contents[0]
    let stream = try await attached(harness, phone, tab)
    harness.socketsUp.setValue(false)
    stream.emit(.sessionEnded)
    let detached = await RemoteRouterTestSupport.settle { !phone.messages(ofType: "detached").isEmpty }
    #expect(detached)
    #expect(phone.messages(ofType: "detached").first?["reason"] as? String == "session ended")
    let closed = await RemoteRouterTestSupport.settle {
      harness.layout?.tab(containingContent: ContentID(rawValue: tab)) == nil
    }
    #expect(closed)
    #expect(harness.layout?.panes.first?.tabs.count == 1)
    harness.send("phone-1", #"{"t":"list","id":9}"#)
    #expect(!Self.listedContents(phone).contains(tab.uuidString))
    #expect(Self.listedContents(phone).contains(harness.contents[1].uuidString))
  }

  /// EOF while the socket is still there: the daemon dropped only this client (or a new session
  /// already took the name), so the tab stays.
  @Test func anEndedStreamWhoseSocketStillExistsKeepsTheTab() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone = harness.openPhone("phone-1")
    let tab = harness.contents[0]
    let stream = try await attached(harness, phone, tab)
    stream.emit(.sessionEnded)
    await RemoteRouterTestSupport.settle { !phone.messages(ofType: "detached").isEmpty }
    for _ in 0..<5 { await Task.megaYield() }
    #expect(harness.layout?.tab(containingContent: ContentID(rawValue: tab)) != nil)
  }

  /// A stream that failed (read error, desync, the session not starting) is not the shell's end:
  /// the tab stays, so it can still be reattached or restored.
  @Test func aFailedStreamKeepsTheTab() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone = harness.openPhone("phone-1")
    let tab = harness.contents[0]
    let stream = try await attached(harness, phone, tab)
    harness.socketsUp.setValue(false)
    stream.emit(.closed(reason: "session read failed"))
    await RemoteRouterTestSupport.settle { !phone.messages(ofType: "detached").isEmpty }
    for _ in 0..<5 { await Task.megaYield() }
    #expect(phone.messages(ofType: "detached").first?["reason"] as? String == "session read failed")
    #expect(harness.layout?.tab(containingContent: ContentID(rawValue: tab)) != nil)
  }

  /// The session ended while a re-attach replaced the stream: the old stream's end
  /// still closes the tab, so the re-attach's wake cannot keep it with a new shell.
  @Test func theEndOfAReplacedStreamStillClosesTheTab() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone = harness.openPhone("phone-1")
    let tab = harness.contents[0]
    let old = try await attached(harness, phone, tab)
    old.hold(.closed)
    defer { old.releaseHeld() }
    harness.socketsUp.setValue(false)
    old.emit(.sessionEnded)
    await old.heldTaken()
    harness.send("phone-1", Self.attach(tab, id: 9))
    old.releaseHeld()
    let closed = await RemoteRouterTestSupport.settle {
      harness.layout?.tab(containingContent: ContentID(rawValue: tab)) == nil
    }
    #expect(closed)
    #expect(phone.messages(ofType: "detached").isEmpty)
  }

  /// Terminate All ends the sessions of tabs that stay: a phone attached to one sees the same
  /// end as an `exit`, and the tab must not close.
  @Test func aSessionTheAppEndsKeepsTheTabForEveryAttachedClient() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone1 = harness.openPhone("phone-1")
    let phone2 = harness.openPhone("phone-2")
    let tab = harness.contents[0]
    harness.send("phone-1", Self.attach(tab, id: 1))
    harness.send("phone-2", Self.attach(tab, id: 1))
    await RemoteRouterTestSupport.settle {
      phone1.messages(ofType: "attached").count == 1 && phone2.messages(ofType: "attached").count == 1
    }
    harness.terminalManager.noteSessionsEndedByApp([tab])
    harness.socketsUp.setValue(false)
    for stream in harness.streams(of: tab) { stream.emit(.sessionEnded) }
    await RemoteRouterTestSupport.settle {
      phone1.messages(ofType: "detached").count == 1 && phone2.messages(ofType: "detached").count == 1
    }
    for _ in 0..<5 { await Task.megaYield() }
    #expect(harness.layout?.tab(containingContent: ContentID(rawValue: tab)) != nil)
  }

  /// Every connection attached to the content gets `detached`; the second close finds no tab and
  /// changes nothing else.
  @Test func everyAttachedConnectionGetsDetachedAndTheTabClosesOnce() async throws {
    let harness = RemoteRouterHarness(clock: TestClock(), liveLayouts: true)
    defer { harness.router.stop() }
    let phone1 = harness.openPhone("phone-1")
    let phone2 = harness.openPhone("phone-2")
    let tab = harness.contents[0]
    harness.send("phone-1", Self.attach(tab, id: 1))
    harness.send("phone-2", Self.attach(tab, id: 1))
    await RemoteRouterTestSupport.settle {
      phone1.messages(ofType: "attached").count == 1 && phone2.messages(ofType: "attached").count == 1
    }
    let streams = harness.streams(of: tab)
    #expect(streams.count == 2)
    harness.socketsUp.setValue(false)
    for stream in streams { stream.emit(.sessionEnded) }
    let detached = await RemoteRouterTestSupport.settle {
      phone1.messages(ofType: "detached").count == 1 && phone2.messages(ofType: "detached").count == 1
    }
    #expect(detached)
    let closed = await RemoteRouterTestSupport.settle {
      harness.layout?.tab(containingContent: ContentID(rawValue: tab)) == nil
    }
    #expect(closed)
    for _ in 0..<5 { await Task.megaYield() }
    #expect(harness.layout?.panes.first?.tabs.count == 1)
    #expect(harness.layout?.tab(containingContent: ContentID(rawValue: harness.contents[1])) != nil)
  }
}
