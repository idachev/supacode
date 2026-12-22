import AppKit
import ComposableArchitecture
import SupacodeSettingsFeature
import SupacodeSettingsShared
import SwiftUI

/// Installs the voice that reads agents' messages, and says what it does with them.
struct ReadAloudSettingsSection: View {
  @Bindable var store: StoreOf<SettingsFeature>
  let voice: SpeechVoice?

  var body: some View {
    Section {
      if let voice {
        SpeechVoiceRow(voice: voice)
      }
      LabeledContent {
        Slider(
          value: $store.speechSpeed, in: GlobalSettings.speechSpeedRange, step: GlobalSettings.speechSpeedStep
        ) {
          Text("Reading speed")
        }
        .labelsHidden()
        .help("How fast messages are read, also on the phone and in the web app")
        Text(store.speechSpeed, format: .number.precision(.fractionLength(2)))
          .monospacedDigit()
          .fixedSize()
      } label: {
        Text("Reading speed")
        Text("1.00 is the voice's own pace. A change counts from the next message you start.")
      }
      Toggle(isOn: $store.speechPreparationEnabled) {
        Text("Prepare agent messages for reading")
        Text("Makes the first sentence when an agent ends its turn, so the sound starts at once.")
      }
      .help("Prepare the start of an agent's message when its turn ends")
      Toggle(isOn: $store.speechDescriptionsEnabled) {
        Text("Describe code and tables")
        Text(
          "Sends messages with code or tables to Haiku through your Claude account, which says in a sentence what "
            + "they hold. Without it code is only announced and tables are read row by row.")
      }
      .help("Let Haiku say what the code blocks and tables of a message hold")
      Toggle(isOn: $store.speechScreenFallbackEnabled) {
        Text("Find messages on the screen")
        Text(
          "When an agent's own files cannot be read (SSH worktrees, other agents), sends the last rows of its "
            + "terminal to Haiku through your Claude account to find the message.")
      }
      .help("Let Haiku find the last message on the terminal screen")
    } header: {
      Text("Read Aloud")
    } footer: {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          "The voice runs on this Mac. bgmtts3-fast by Глас БГ / BRAIN++ (CC BY 4.0), "
            + "based on Kartoffel-TinyVoca-v0.4 by Sebastian Bodza.")
        if !Self.hasEspeak {
          Text("Optional, for English sounds in English words: `brew install espeak-ng`")
            .textSelection(.enabled)
        }
      }
    }
  }

  private static var hasEspeak: Bool {
    FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/espeak-ng")
  }
}

private struct SpeechVoiceRow: View {
  let voice: SpeechVoice

  var body: some View {
    LabeledContent {
      switch voice.state {
      case .notInstalled, .failed:
        Button("Install") { Task { await voice.install() } }
          .help("Download the voice (about 55 MB) and set up its private Python environment")
      case .installing:
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Installing")
      case .ready:
        ControlGroup {
          Label("Installed", systemImage: "checkmark")
          Button("Reinstall") { Task { await voice.install() } }
            .help("Download the voice and set it up again")
        }
      }
    } label: {
      Text("Voice")
      switch voice.state {
      case .notInstalled: Text("Not installed. It needs uv (`brew install uv`) and about 240 MB on disk.")
      case .installing(let step): Text(step?.title ?? "Starting…")
      case .ready: Text("Reads Bulgarian and English.")
      case .failed(let message): Text(message).foregroundStyle(.red)
      }
    }
  }
}
