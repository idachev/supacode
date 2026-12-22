---
name: shortcut-labels-in-tests
description: Read when a test asserts text that holds a keyboard shortcut (an alert, a tooltip), or when such a test fails only sometimes.
paths:
  - "supacodeTests/**"
---

# A shortcut's label follows the live keyboard layout

`AppShortcut.display` reads the Mac's active input source for letter keys. A test that computes it once and
compares later can fail when the layout switches in between (US / Bulgarian Phonetic); under the full parallel run
that gap is tens of seconds.

In such a test set `settingsFile.global.shortcutOverrides = [.<id>: .layoutIndependent]` (⌘⌃↩, in
`AppShortcutOverrideTestSupport.swift`), use `@Test(.dependencies)`, and expect the literal `⌘⌃↩`.

**Why:** three archive-confirmation tests failed now and then on 2026-12-09 and 2026-12-22. The layout switch is the
explanation that fits (only the tests with a letter label failed); it was not reproduced on purpose.
