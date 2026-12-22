import Carbon.HIToolbox
import SupacodeSettingsShared

nonisolated extension AppShortcutOverride {
  /// ⌘⌃↩: its label is the same on every keyboard layout. A letter key shows the
  /// live layout's character, so switching the input source mid-run changes it.
  static let layoutIndependent = AppShortcutOverride(keyCode: UInt16(kVK_Return), modifiers: [.command, .control])
}
