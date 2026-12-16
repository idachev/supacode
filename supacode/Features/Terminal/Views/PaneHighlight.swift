import AppKit
import ComposableArchitecture
import SwiftUI

/// Fork (РС4, РС5): the accent border of the focused pane in a split, and the flash that marks the
/// pane a close confirmation is about, first without the dialog and then while it shows. View-only:
/// the main and remote windows read the pending confirmation their reducers already hold
/// (`LayoutFeature.State.alertPaneID`, the remote Close Tab alert); no reducer state is added.
nonisolated enum PaneHighlight {
  /// The steady border of the focused pane in a split.
  static let focusBorderWidth: CGFloat = 2
  /// The flashing border of a close confirmation's pane: a little heavier, so it reads as an alert.
  static let flashBorderWidth: CGFloat = 3
  /// How long one lit or dark step of a pulse lasts.
  static let pulseOn: Duration = .milliseconds(160)
  static let pulseOff: Duration = .milliseconds(120)
  /// The fade between a lit and a dark step.
  static let pulseFade: Double = 0.08
  /// Pulses before the dialog appears, and pulses while it shows; the border then stays lit.
  static let pulsesBeforeDialog = 2
  static let pulsesWithDialog = 3

  nonisolated struct FlashStep: Equatable, Sendable {
    let isLit: Bool
    let duration: Duration
  }

  /// РС4: only the focused pane of a view that shows more than one pane. A single pane, or the
  /// one pane a zoomed split shows, is always the working one and gets no border.
  static func showsFocusBorder(isFocused: Bool, isSplit: Bool, isZoomed: Bool) -> Bool {
    isFocused && isSplit && !isZoomed
  }

  /// A split on the way from the root to a zoomed pane whose other side holds a pane the zoom hides.
  nonisolated struct HiddenPaneStep: Equatable, Sendable {
    let axis: SplitDirection
    /// The zoomed pane is on the split's left (horizontal) or top (vertical) side.
    let isLeading: Bool
  }

  /// The edges of a zoomed pane behind which other panes of its tab wait: the hidden side of
  /// every split around it.
  static func hiddenPaneEdges(_ steps: [HiddenPaneStep]) -> Edge.Set {
    steps.reduce(into: Edge.Set()) { edges, step in
      switch (step.axis, step.isLeading) {
      case (.horizontal, true): edges.insert(.trailing)
      case (.horizontal, false): edges.insert(.leading)
      case (.vertical, true): edges.insert(.bottom)
      case (.vertical, false): edges.insert(.top)
      }
    }
  }

  /// The line on an edge toward hidden panes: thinner and fainter than the focus border.
  static let hiddenPaneEdgeWidth: CGFloat = 1.5
  static let hiddenPaneEdgeOpacity: Double = 0.55
  /// The soft glow from that line into the pane.
  static let hiddenPaneGlowDepth: CGFloat = 12
  static let hiddenPaneGlowOpacity: Double = 0.22

  /// РС5: the flash, lit first. With Reduce Motion there is no pulse: the border just stays lit
  /// while the dialog is up.
  static func flashSteps(reduceMotion: Bool) -> [FlashStep] {
    guard !reduceMotion else { return [] }
    let pulse = [FlashStep(isLit: true, duration: pulseOn), FlashStep(isLit: false, duration: pulseOff)]
    return Array(repeating: pulse, count: pulsesBeforeDialog + pulsesWithDialog).flatMap { $0 }
  }

  /// How long a close confirmation waits for the pulses before the dialog; none with Reduce Motion.
  static func dialogDelay(reduceMotion: Bool) -> Duration {
    reduceMotion ? .zero : (pulseOn + pulseOff) * pulsesBeforeDialog
  }

  /// Whether the dialog of `heldAlertID` (a confirmation whose pane flashes on screen) still waits.
  /// Keyed by the alert's id, so every new confirmation waits again.
  static func isDialogHeld(heldAlertID: UUID?, releasedAlertID: UUID?, reduceMotion: Bool) -> Bool {
    guard let heldAlertID, !reduceMotion else { return false }
    return releasedAlertID != heldAlertID
  }

  /// РС6: which key events the hold swallows, so a reflexive Return before the dialog never
  /// reaches the terminal. A key pressed in the holding window during the hold is swallowed, and
  /// so is that key's release, whenever and wherever it comes, so the terminal never sees half a
  /// pair. A key pressed before the hold keeps its release; other windows keep every key.
  nonisolated struct HoldKeyFilter: Equatable, Sendable {
    enum Phase: Sendable {
      case down
      case up
    }

    private(set) var swallowedKeyCodes: Set<UInt16> = []

    /// A swallowed press still waits for its release, so the filter must stay installed.
    var isAwaitingKeyUps: Bool { !swallowedKeyCodes.isEmpty }

    mutating func shouldSwallow(
      _ phase: Phase, keyCode: UInt16, eventWindowNumber: Int, holdWindowNumber: Int?, isHolding: Bool
    ) -> Bool {
      switch phase {
      case .down:
        guard isHolding, let holdWindowNumber, eventWindowNumber == holdWindowNumber else { return false }
        swallowedKeyCodes.insert(keyCode)
        return true
      case .up:
        return swallowedKeyCodes.remove(keyCode) != nil
      }
    }
  }
}

nonisolated extension SplitTree {
  /// The splits around the zoomed leaf whose other side holds a leaf that `isCounted` accepts;
  /// empty when nothing is zoomed.
  func zoomedPaneSteps(counting isCounted: (Leaf) -> Bool) -> [PaneHighlight.HiddenPaneStep] {
    guard let root, let zoomed, case .leaf = zoomed, let path = root.path(to: zoomed) else { return [] }
    var steps: [PaneHighlight.HiddenPaneStep] = []
    var node = root
    for component in path.path {
      guard case .split(let split) = node else { break }
      let isLeading = component == .left
      let (inside, outside) = isLeading ? (split.left, split.right) : (split.right, split.left)
      if outside.leaves().contains(where: isCounted) {
        steps.append(.init(axis: split.direction, isLeading: isLeading))
      }
      node = inside
    }
    return steps
  }
}

/// The accent border a pane draws over itself: steady on the focused pane of a split (РС4),
/// pulsing while a close confirmation targets the pane (РС5); the flash wins over the steady
/// border, so a focused pane still visibly flashes. A zoomed pane instead marks the edges behind
/// which its tab's other panes wait. An overlay only: the pane's size, and so a terminal's grid,
/// never changes.
struct PaneHighlightBorder: View {
  let showsFocusBorder: Bool
  /// The id of the pending close confirmation this pane is the target of.
  let flashID: UUID?
  var hiddenPaneEdges: Edge.Set = []

  @State private var isFlashLit = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if let flashID {
        Rectangle()
          .strokeBorder(Color.accentColor, lineWidth: PaneHighlight.flashBorderWidth)
          .opacity(isFlashLit ? 1 : 0)
          .task(id: flashID) { await flash() }
      } else if showsFocusBorder {
        Rectangle()
          .strokeBorder(Color.accentColor, lineWidth: PaneHighlight.focusBorderWidth)
      } else {
        ForEach(Edge.allCases.filter { hiddenPaneEdges.contains(Edge.Set($0)) }, id: \.self) { edge in
          HiddenPaneEdge(edge: edge)
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func flash() async {
    isFlashLit = true
    for step in PaneHighlight.flashSteps(reduceMotion: reduceMotion) {
      withAnimation(.easeInOut(duration: PaneHighlight.pulseFade)) { isFlashLit = step.isLit }
      do { try await Task.sleep(for: step.duration) } catch { return }
    }
    withAnimation(.easeInOut(duration: PaneHighlight.pulseFade)) { isFlashLit = true }
  }
}

/// One edge of a zoomed pane toward hidden panes: a faint accent line with a glow that fades
/// into the pane.
private struct HiddenPaneEdge: View {
  let edge: Edge

  var body: some View {
    let isVertical = edge == .leading || edge == .trailing
    ZStack(alignment: alignment) {
      LinearGradient(
        colors: [Color.accentColor.opacity(PaneHighlight.hiddenPaneGlowOpacity), Color.accentColor.opacity(0)],
        startPoint: outer,
        endPoint: inner)
      Color.accentColor
        .opacity(PaneHighlight.hiddenPaneEdgeOpacity)
        .frame(
          width: isVertical ? PaneHighlight.hiddenPaneEdgeWidth : nil,
          height: isVertical ? nil : PaneHighlight.hiddenPaneEdgeWidth)
    }
    .frame(
      width: isVertical ? PaneHighlight.hiddenPaneGlowDepth : nil,
      height: isVertical ? nil : PaneHighlight.hiddenPaneGlowDepth
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
  }

  private var alignment: Alignment {
    switch edge {
    case .top: .top
    case .bottom: .bottom
    case .leading: .leading
    case .trailing: .trailing
    }
  }

  private var outer: UnitPoint {
    switch edge {
    case .top: .top
    case .bottom: .bottom
    case .leading: .leading
    case .trailing: .trailing
    }
  }

  private var inner: UnitPoint {
    switch edge {
    case .top: .bottom
    case .bottom: .top
    case .leading: .trailing
    case .trailing: .leading
    }
  }
}

extension View {
  /// Presents a store-driven alert like `.alert(_:)`, holding back a close confirmation whose pane
  /// flashes on screen (`heldAlertID`) for the pulses before the dialog (РС5). A nil
  /// `heldAlertID` presents at once.
  func paneCloseConfirmationAlert<Action>(
    _ alert: Binding<Store<AlertState<Action>, Action>?>,
    heldAlertID: UUID?
  ) -> some View {
    modifier(PaneCloseConfirmationAlert(alert: alert, heldAlertID: heldAlertID))
  }
}

private struct PaneCloseConfirmationAlert<Action>: ViewModifier {
  let alert: Binding<Store<AlertState<Action>, Action>?>
  let heldAlertID: UUID?

  @State private var releasedAlertID: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let isHeld = PaneHighlight.isDialogHeld(
      heldAlertID: heldAlertID, releasedAlertID: releasedAlertID, reduceMotion: reduceMotion)
    content
      .alert(isHeld ? .constant(nil) : alert)
      // РС6: keys typed while the dialog waits go nowhere, not to the terminal.
      .background(PaneHoldKeySwallower(isHolding: isHeld))
      .task(id: heldAlertID) {
        guard let heldAlertID else { return }
        do { try await Task.sleep(for: PaneHighlight.dialogDelay(reduceMotion: reduceMotion)) } catch { return }
        releasedAlertID = heldAlertID
      }
  }
}

/// РС6: a local key monitor for the window that holds a close confirmation back, installed only
/// while the hold runs (and until the releases of the keys it swallowed arrive), removed when the
/// hold ends or the view leaves its window. Never swallows another window's keys
/// (`PaneHighlight.HoldKeyFilter`).
private struct PaneHoldKeySwallower: NSViewRepresentable {
  let isHolding: Bool

  func makeNSView(context: Context) -> PaneHoldKeySwallowerView {
    PaneHoldKeySwallowerView()
  }

  func updateNSView(_ nsView: PaneHoldKeySwallowerView, context: Context) {
    nsView.isHolding = isHolding
  }

  static func dismantleNSView(_ nsView: PaneHoldKeySwallowerView, coordinator: ()) {
    nsView.stop()
  }
}

@MainActor
private final class PaneHoldKeySwallowerView: NSView {
  var isHolding = false {
    didSet {
      if isHolding != oldValue { sync() }
    }
  }
  private var filter = PaneHighlight.HoldKeyFilter()
  private var monitor: Any?

  nonisolated deinit {}

  // Never claim the pointer.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stop() } else { sync() }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    filter = PaneHighlight.HoldKeyFilter()
  }

  /// Installs the monitor while it has work, removes it once it has none.
  private func sync() {
    let needed = window != nil && (isHolding || filter.isAwaitingKeyUps)
    if needed, monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
        // Local monitors run on the main thread.
        let swallowed = MainActor.assumeIsolated { self?.swallows(event) ?? false }
        return swallowed ? nil : event
      }
    } else if !needed, monitor != nil {
      stop()
    }
  }

  private func swallows(_ event: NSEvent) -> Bool {
    let swallowed = filter.shouldSwallow(
      event.type == .keyDown ? .down : .up,
      keyCode: event.keyCode,
      eventWindowNumber: event.windowNumber,
      holdWindowNumber: window?.windowNumber,
      isHolding: isHolding)
    if !isHolding, !filter.isAwaitingKeyUps {
      // The last awaited release: remove the monitor, outside its own handler.
      Task { @MainActor [weak self] in self?.sync() }
    }
    return swallowed
  }
}
