import AppKit
import SwiftUI
import Testing

@testable import supacode

@MainActor
struct WindowFocusObserverViewTests {
  private static let shown = WindowActivityState(isKeyWindow: true, isVisible: true)

  /// The first terminal of an empty worktree rebuilds the view: the outgoing
  /// observer leaves last and must not mark the new terminal hidden.
  @Test func rebuildingTheViewKeepsTheWindowVisible() {
    let model = RebuiltModel()
    let window = ShownWindow()
    let hostingView = NSHostingView(rootView: RebuiltView(model: model))
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    #expect(model.accepted.last == Self.shown)

    model.generation += 1
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    hostingView.layoutSubtreeIfNeeded()

    #expect(model.observers.count == 2, "the view was not rebuilt")
    #expect(model.accepted.last == Self.shown)
  }

  @Test func leavingTheWindowForGoodReportsInactive() {
    let model = RebuiltModel()
    let window = ShownWindow()
    window.contentView = NSHostingView(rootView: RebuiltView(model: model))
    window.contentView?.layoutSubtreeIfNeeded()

    window.contentView = nil

    #expect(model.accepted.last == .inactive)
  }

  @Test func anObserverOutsideAWindowHasNoReading() throws {
    let reader = WindowActivityReader()
    let window = ShownWindow()
    window.contentView = NSHostingView(
      rootView: Text("terminal").background(WindowFocusObserverView(reader: reader) { _, _ in }))
    window.contentView?.layoutSubtreeIfNeeded()
    let reading = try #require(reader.current)
    #expect(reading.activity == Self.shown)

    reading.observer.removeFromSuperview()

    #expect(reader.current == nil)
  }

  @Test func leavingCountsOnlyWhenNoOtherObserverIsMounted() {
    let window = ShownWindow()
    let observers = [NSView(), NSView(), NSView()]
    let arbiter = WindowActivityArbiter()
    for observer in observers {
      window.contentView?.addSubview(observer)
      #expect(arbiter.accepts(reportFrom: observer))
    }
    #expect(arbiter.accepts(reportFrom: observers[0]), "a late report from the oldest")

    observers[0].removeFromSuperview()
    #expect(!arbiter.accepts(reportFrom: observers[0]))
    observers[2].removeFromSuperview()
    #expect(!arbiter.accepts(reportFrom: observers[2]))
    observers[1].removeFromSuperview()
    #expect(arbiter.accepts(reportFrom: observers[1]))
  }

  @Test func aReplacedObserverCountsAgainInAnotherWindow() {
    let (first, second) = (ShownWindow(), ShownWindow())
    let (moved, replacement) = (NSView(), NSView())
    let arbiter = WindowActivityArbiter()
    first.contentView?.addSubview(moved)
    #expect(arbiter.accepts(reportFrom: moved))
    first.contentView?.addSubview(replacement)
    #expect(arbiter.accepts(reportFrom: replacement))

    second.contentView?.addSubview(moved)
    #expect(arbiter.accepts(reportFrom: moved))
    replacement.removeFromSuperview()

    #expect(!arbiter.accepts(reportFrom: replacement))
  }
}

/// Reports itself shown and key, whatever the test machine's screen does.
private final class ShownWindow: NSWindow {
  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
  }

  override var isKeyWindow: Bool { true }
  override var occlusionState: NSWindow.OcclusionState { .visible }

  nonisolated deinit {}
}

@MainActor
@Observable
private final class RebuiltModel {
  var generation = 0
  @ObservationIgnored let arbiter = WindowActivityArbiter()
  @ObservationIgnored var observers: [NSView] = []
  @ObservationIgnored var accepted: [WindowActivityState] = []

  nonisolated deinit {}
}

private struct RebuiltView: View {
  let model: RebuiltModel

  var body: some View {
    Text("terminal")
      .background(
        WindowFocusObserverView { [weak model] observer, activity in
          guard let model else { return }
          if !model.observers.contains(observer) { model.observers.append(observer) }
          if model.arbiter.accepts(reportFrom: observer) { model.accepted.append(activity) }
        }
      )
      .id(model.generation)
  }
}
