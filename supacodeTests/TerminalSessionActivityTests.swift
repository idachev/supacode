import Foundation
import Testing

@testable import supacode

struct TerminalSessionActivityTests {
  private typealias Entry = TerminalSessionProbe.ProcessEntry

  private func reading(foreground: pid_t, extra: [Entry] = []) -> TerminalSessionReading {
    TerminalSessionProbe.reading(
      root: 10,
      processes: extra + [
        Entry(pid: 10, parent: 1, group: 10, foregroundGroup: foreground),
        Entry(pid: 11, parent: 10, group: 11, foregroundGroup: foreground),
      ])
  }

  @Test func shellInTheForegroundIsAtItsPrompt() {
    #expect(reading(foreground: 11) == .prompt)
  }

  @Test func commandInTheForegroundHoldsTheTerminal() {
    let command = Entry(pid: 20, parent: 11, group: 20, foregroundGroup: 20)
    #expect(reading(foreground: 20, extra: [command]) == .command(group: 20))
  }

  @Test func backgroundJobDoesNotHoldTheTerminal() {
    let job = Entry(pid: 20, parent: 11, group: 20, foregroundGroup: 11)
    #expect(reading(foreground: 11, extra: [job]) == .prompt)
  }

  @Test func runningSessionWithoutAKnownCommandIsAtItsPrompt() {
    let shellAsRoot = Entry(pid: 10, parent: 1, group: 10, foregroundGroup: 10)
    #expect(TerminalSessionProbe.reading(root: 10, processes: [shellAsRoot]) == .prompt)
    #expect(reading(foreground: 0) == .prompt)
  }

  @Test func deadSessionIsUnavailable() {
    #expect(TerminalSessionProbe.read(root: pid_t.max) == .unavailable)
  }
}
