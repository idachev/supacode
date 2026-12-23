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

    #expect(model.raw.last == .inactive, "the outgoing observer no longer reports last")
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

  @Test func anObserverOutsideAWindowHasNoReading() {
    #expect(WindowActivityReader().current == nil)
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
  @ObservationIgnored var arbiter = WindowActivityArbiter()
  @ObservationIgnored var raw: [WindowActivityState] = []
  @ObservationIgnored var accepted: [WindowActivityState] = []

  nonisolated deinit {}
}

private struct RebuiltView: View {
  let model: RebuiltModel

  var body: some View {
    Text("terminal")
      .background(
        WindowFocusObserverView { observer, activity in
          model.raw.append(activity)
          if model.arbiter.accepts(reportFrom: observer) { model.accepted.append(activity) }
        }
      )
      .id(model.generation)
  }
}
