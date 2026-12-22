import Sharing
import SupacodeSettingsShared
import SwiftUI

/// Starts and stops the reading of a terminal's last message, and shows why it could not be read.
struct SpeechButton: View {
  let state: SpeechReader.State
  let toggle: () -> Void
  let dismissError: () -> Void

  @Shared(.settingsFile) private var settingsFile

  var body: some View {
    Button(action: toggle) {
      Label(title, systemImage: systemImage)
        .labelStyle(.iconOnly)
        .symbolEffect(.pulse, isActive: state == .preparing)
        .frame(minWidth: TerminalTabBarMetrics.barHeight, minHeight: TerminalTabBarMetrics.barHeight)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(state.isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
    .help(
      AppShortcut.helpText(
        title, shortcut: AppShortcuts.readLastMessage.effective(from: settingsFile.global.shortcutOverrides))
    )
    .popover(isPresented: Binding(get: { errorText != nil }, set: { if !$0 { dismissError() } })) {
      Text(errorText ?? "")
        .frame(maxWidth: 280)
        .fixedSize(horizontal: false, vertical: true)
        .padding()
    }
  }

  private var title: String {
    switch state {
    case .idle, .failed: "Read Last Message"
    case .preparing, .playing(isApproximate: false): "Stop Reading"
    case .playing(isApproximate: true): "Stop Reading (found on the screen, so approximate)"
    }
  }

  private var systemImage: String {
    switch state {
    case .idle, .preparing: "speaker.wave.2"
    case .playing: "stop.fill"
    case .failed: "speaker.slash"
    }
  }

  private var errorText: String? {
    guard case .failed(let message) = state else { return nil }
    return message.prefix(1).uppercased() + message.dropFirst() + "."
  }
}
