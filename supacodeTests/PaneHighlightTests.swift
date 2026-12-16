import Foundation
import SwiftUI
import Testing

@testable import supacode

/// РС4 / РС5: the focused-pane border rule and the close confirmation's flash schedule.
struct PaneHighlightTests {
  // MARK: - Focus border (РС4)

  @Test func onlyTheFocusedPaneOfAnUnzoomedSplitHasTheBorder() {
    #expect(PaneHighlight.showsFocusBorder(isFocused: true, isSplit: true, isZoomed: false))
    #expect(!PaneHighlight.showsFocusBorder(isFocused: false, isSplit: true, isZoomed: false))
  }

  @Test func aSinglePaneHasNoBorder() {
    #expect(!PaneHighlight.showsFocusBorder(isFocused: true, isSplit: false, isZoomed: false))
  }

  @Test func aZoomedSplitShowsOnePaneAndHasNoBorder() {
    #expect(!PaneHighlight.showsFocusBorder(isFocused: true, isSplit: true, isZoomed: true))
  }

  // MARK: - Flash (РС5)

  @Test func theFlashPulsesBeforeAndWithTheDialog() {
    let steps = PaneHighlight.flashSteps(reduceMotion: false)
    let pulses = PaneHighlight.pulsesBeforeDialog + PaneHighlight.pulsesWithDialog
    #expect(steps.count == pulses * 2)
    // Lit first, then alternating, so every pulse is one lit and one dark step.
    for (index, step) in steps.enumerated() {
      #expect(step.isLit == index.isMultiple(of: 2))
    }
    #expect((1...2).contains(PaneHighlight.pulsesBeforeDialog))
    #expect((2...3).contains(PaneHighlight.pulsesWithDialog))
  }

  @Test func theDialogWaitsForThePulsesBeforeIt() {
    let delay = PaneHighlight.dialogDelay(reduceMotion: false)
    let steps = PaneHighlight.flashSteps(reduceMotion: false)
    let beforeDialog = steps.prefix(PaneHighlight.pulsesBeforeDialog * 2).reduce(Duration.zero) { $0 + $1.duration }
    #expect(delay == beforeDialog)
    #expect(delay >= .milliseconds(400) && delay <= .milliseconds(600))
    let total = steps.reduce(Duration.zero) { $0 + $1.duration }
    #expect(total >= .milliseconds(1200) && total <= .milliseconds(1700))
  }

  @Test func reduceMotionHasNoPulseAndNoDelay() {
    #expect(PaneHighlight.flashSteps(reduceMotion: true).isEmpty)
    #expect(PaneHighlight.dialogDelay(reduceMotion: true) == .zero)
  }

  @Test func aHeldConfirmationWaitsUntilItsOwnReleaseOnly() {
    let first = UUID()
    let second = UUID()
    #expect(PaneHighlight.isDialogHeld(heldAlertID: first, releasedAlertID: nil, reduceMotion: false))
    #expect(!PaneHighlight.isDialogHeld(heldAlertID: first, releasedAlertID: first, reduceMotion: false))
    // A new confirmation waits again even though an earlier one was released.
    #expect(PaneHighlight.isDialogHeld(heldAlertID: second, releasedAlertID: first, reduceMotion: false))
  }

  @Test func anAlertWithoutAFlashingPaneOrUnderReduceMotionIsNotHeld() {
    #expect(!PaneHighlight.isDialogHeld(heldAlertID: nil, releasedAlertID: nil, reduceMotion: false))
    #expect(!PaneHighlight.isDialogHeld(heldAlertID: UUID(), releasedAlertID: nil, reduceMotion: true))
  }

  // MARK: - Keys during the hold (РС6)

  private typealias Filter = PaneHighlight.HoldKeyFilter

  @Test func aKeyPressedInTheHoldingWindowDuringTheHoldIsSwallowedWithItsRelease() {
    var filter = Filter()
    let down = filter.shouldSwallow(.down, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: true)
    #expect(down)
    #expect(filter.isAwaitingKeyUps)
    // The release comes after the dialog showed (hold over) and in the dialog's window: still swallowed.
    let up = filter.shouldSwallow(.up, keyCode: 36, eventWindowNumber: 9, holdWindowNumber: 7, isHolding: false)
    #expect(up)
    #expect(!filter.isAwaitingKeyUps)
    // A second release of the same key is not ours.
    let again = filter.shouldSwallow(.up, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: false)
    #expect(!again)
  }

  @Test func anotherWindowsKeysAreNeverSwallowed() {
    var filter = Filter()
    let down = filter.shouldSwallow(.down, keyCode: 36, eventWindowNumber: 8, holdWindowNumber: 7, isHolding: true)
    #expect(!down)
    let up = filter.shouldSwallow(.up, keyCode: 36, eventWindowNumber: 8, holdWindowNumber: 7, isHolding: true)
    #expect(!up)
    #expect(!filter.isAwaitingKeyUps)
  }

  @Test func keysAfterTheHoldOrWithoutAWindowPassThrough() {
    var filter = Filter()
    let afterHold = filter.shouldSwallow(
      .down, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: false)
    #expect(!afterHold)
    let noWindow = filter.shouldSwallow(
      .down, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: nil, isHolding: true)
    #expect(!noWindow)
    #expect(!filter.isAwaitingKeyUps)
  }

  @Test func theReleaseOfAKeyPressedBeforeTheHoldReachesTheTerminal() {
    var filter = Filter()
    // Shift held down before ⌘W, or W itself: its press was not swallowed, so neither is its release.
    let up = filter.shouldSwallow(.up, keyCode: 13, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: true)
    #expect(!up)
  }

  @Test func repeatsOfOneKeyAwaitOneRelease() {
    var filter = Filter()
    for _ in 0..<3 {
      _ = filter.shouldSwallow(.down, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: true)
    }
    _ = filter.shouldSwallow(.down, keyCode: 49, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: true)
    #expect(filter.swallowedKeyCodes == [36, 49])
    _ = filter.shouldSwallow(.up, keyCode: 36, eventWindowNumber: 7, holdWindowNumber: 7, isHolding: true)
    #expect(filter.swallowedKeyCodes == [49])
  }

  // MARK: - Edges toward the panes a zoom hides

  private typealias Tree = SplitTree<PaneID>

  /// `left` with `top` to its right, and `bottom` under `top`: left | (top / bottom).
  private struct NestedTree {
    let left = PaneID()
    let top = PaneID()
    let bottom = PaneID()
    let tree: Tree

    init() throws {
      tree = try Tree(view: left)
        .inserting(view: top, at: left, direction: .right)
        .inserting(view: bottom, at: top, direction: .down)
    }
  }

  private func edges(_ tree: Tree, zooming pane: PaneID, windowed: Set<PaneID> = []) -> Edge.Set {
    let zoomed = tree.settingZoomed(tree.find(id: pane.rawValue))
    return PaneHighlight.hiddenPaneEdges(zoomed.zoomedPaneSteps { !windowed.contains($0) })
  }

  @Test func anUnzoomedTreeHasNoHiddenPaneEdges() throws {
    let nested = try NestedTree()
    #expect(PaneHighlight.hiddenPaneEdges(nested.tree.zoomedPaneSteps { _ in true }).isEmpty)
  }

  @Test func aZoomedSinglePaneHasNoHiddenPaneEdges() {
    let pane = PaneID()
    #expect(edges(Tree(view: pane), zooming: pane).isEmpty)
  }

  @Test func sideBySidePanesPointAtEachOther() throws {
    let (left, right) = (PaneID(), PaneID())
    let tree = try Tree(view: left).inserting(view: right, at: left, direction: .right)
    #expect(edges(tree, zooming: left) == .trailing)
    #expect(edges(tree, zooming: right) == .leading)
  }

  @Test func stackedPanesPointAtEachOther() throws {
    let (top, bottom) = (PaneID(), PaneID())
    let tree = try Tree(view: top).inserting(view: bottom, at: top, direction: .down)
    #expect(edges(tree, zooming: top) == .bottom)
    #expect(edges(tree, zooming: bottom) == .top)
  }

  @Test func aNestedPaneGetsAnEdgeForEverySplitAroundIt() throws {
    let nested = try NestedTree()
    #expect(edges(nested.tree, zooming: nested.left) == .trailing)
    #expect(edges(nested.tree, zooming: nested.top) == [.leading, .bottom])
    #expect(edges(nested.tree, zooming: nested.bottom) == [.leading, .top])
  }

  @Test func aSideOfOnlyWindowedPanesHasNoEdge() throws {
    let nested = try NestedTree()
    #expect(edges(nested.tree, zooming: nested.left, windowed: [nested.top, nested.bottom]).isEmpty)
    #expect(edges(nested.tree, zooming: nested.left, windowed: [nested.top]) == .trailing)
    #expect(edges(nested.tree, zooming: nested.top, windowed: [nested.left]) == .bottom)
  }

  @Test func theRemoteTreeGivesTheSameEdges() {
    let tree: RemoteClientLayoutNode = .split(
      direction: "horizontal", ratio: 0.5, left: .pane("a"),
      right: .split(direction: "vertical", ratio: 0.5, left: .pane("b"), right: .pane("c")))
    #expect(PaneHighlight.hiddenPaneEdges(tree.steps(toPane: "a")) == .trailing)
    #expect(PaneHighlight.hiddenPaneEdges(tree.steps(toPane: "b")) == [.leading, .bottom])
    #expect(PaneHighlight.hiddenPaneEdges(tree.steps(toPane: "c")) == [.leading, .top])
    #expect(PaneHighlight.hiddenPaneEdges(tree.steps(toPane: "missing")).isEmpty)
    #expect(PaneHighlight.hiddenPaneEdges(RemoteClientLayoutNode.pane("a").steps(toPane: "a")).isEmpty)
  }
}
