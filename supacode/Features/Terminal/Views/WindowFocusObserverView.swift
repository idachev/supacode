import AppKit
import SwiftUI

struct WindowActivityState: Equatable {
  let isKeyWindow: Bool
  let isVisible: Bool

  static let inactive = Self(isKeyWindow: false, isVisible: false)
}

/// Decides whether a report counts when a view rebuild overlaps observers.
/// SwiftUI mounts the new one before it removes the old, so the old one's
/// "no window" arrives last and would hide a terminal that is on screen.
@MainActor
final class WindowActivityArbiter {
  private let mounted = NSHashTable<NSView>.weakObjects()

  nonisolated deinit {}

  /// "No window" counts only once no other observer is in a window, so the
  /// order the observers come and go in does not matter.
  func accepts(reportFrom observer: NSView) -> Bool {
    guard observer.window == nil else {
      mounted.add(observer)
      return true
    }
    mounted.remove(observer)
    return mounted.allObjects.allSatisfy { $0.window == nil }
  }
}

/// Fresh reads of the observed window's activity, so consumers never resolve
/// against `NSApp.keyWindow` (which can be another window, e.g. the palette).
/// Wired by exactly one `WindowFocusObserverView`.
@MainActor
final class WindowActivityReader {
  fileprivate weak var view: WindowFocusObserverNSView?

  /// Nil while no observer is in a window: unknown, never "hidden".
  var current: (observer: NSView, activity: WindowActivityState)? {
    guard let view, let activity = view.currentActivity else { return nil }
    return (view, activity)
  }

  nonisolated deinit {}
}

struct WindowFocusObserverView: NSViewRepresentable {
  var reader: WindowActivityReader?
  let onWindowActivityChanged: (NSView, WindowActivityState) -> Void

  func makeNSView(context: Context) -> WindowFocusObserverNSView {
    let view = WindowFocusObserverNSView()
    view.onWindowActivityChanged = onWindowActivityChanged
    reader?.view = view
    return view
  }

  func updateNSView(_ nsView: WindowFocusObserverNSView, context: Context) {
    nsView.onWindowActivityChanged = onWindowActivityChanged
    reader?.view = nsView
  }
}

final class WindowFocusObserverNSView: NSView {
  var onWindowActivityChanged: (NSView, WindowActivityState) -> Void = { _, _ in }
  private var observers: [NSObjectProtocol] = []
  private var appActivationObserver: NSObjectProtocol?
  private weak var observedWindow: NSWindow?
  private var lastEmittedActivity: WindowActivityState?

  /// Fresh pull-based read; nil while detached from a window (unknown), unlike
  /// the push path's deliberate `.inactive` emit for a windowless observer.
  var currentActivity: WindowActivityState? {
    window == nil ? nil : activityState
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateObservers()
  }

  private var activityState: WindowActivityState {
    guard let window else { return .inactive }
    return WindowActivityState(
      isKeyWindow: window.isKeyWindow,
      isVisible: window.occlusionState.contains(.visible)
    )
  }

  private func updateObservers() {
    // A stale not-visible cache must not outlive an app activation; force a
    // fresh emit past the dedupe so re-activation always heals (#757).
    if appActivationObserver == nil {
      appActivationObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.emitActivityIfNeeded(force: true)
        }
      }
    }
    if observedWindow === window {
      emitActivityIfNeeded()
      return
    }
    clearObservers()
    observedWindow = window
    guard let window else {
      emitActivityIfNeeded(force: true)
      return
    }
    let center = NotificationCenter.default
    for name in [
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
      NSWindow.didChangeOcclusionStateNotification,
    ] {
      observers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
          Task { @MainActor [weak self] in
            self?.emitActivityIfNeeded()
          }
        })
    }
    emitActivityIfNeeded(force: true)
  }

  private func emitActivityIfNeeded(force: Bool = false) {
    let activity = activityState
    guard force || activity != lastEmittedActivity else { return }
    lastEmittedActivity = activity
    onWindowActivityChanged(self, activity)
  }

  private func clearObservers() {
    let center = NotificationCenter.default
    for observer in observers {
      center.removeObserver(observer)
    }
    observers.removeAll()
  }

  nonisolated deinit {
    MainActor.assumeIsolated {
      clearObservers()
      if let appActivationObserver {
        NotificationCenter.default.removeObserver(appActivationObserver)
      }
    }
  }
}
