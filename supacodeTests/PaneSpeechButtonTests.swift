import AppKit
import DependenciesTestSupport
import SwiftUI
import Testing

@testable import supacode

/// The strip's read-aloud button resolves its terminal from the runtime, which
/// is not observable: after a relaunch the strip draws before the content wakes.
@MainActor
struct PaneSpeechButtonTests {
  @Test(.dependencies) func buttonAppearsWhenTheTerminalWakesAfterTheStripWasDrawn() {
    let content = ChromeTabContent(id: ContentID())
    let runtime = ContentRuntime()
    let host = NSHostingView(rootView: PaneSpeechButton(contentID: content.id, runtime: runtime, epoch: 0))
    #expect(host.fittingSize.width == 0)

    content.terminalChrome.hasAgent = true
    #expect(runtime.provision(content, at: .fallback))
    host.rootView = PaneSpeechButton(contentID: content.id, runtime: runtime, epoch: 1)
    #expect(host.fittingSize.width > 0)
  }
}
