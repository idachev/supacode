---
name: macos-permission-hangs-shell
description: Read when a login shell (`zsh -lc`) started by a new build, a test host or an app copy hangs, or macOS asks for folder access.
paths:
  - "supacode/Features/AgentPresence/ModelCommandRunner.swift"
  - "supacode/Features/Speech/**"
  - "supacodeTests/**"
---

# A new build can hang in the owner's shell profile

The app runs commands through `/bin/zsh -lc`, which reads the owner's `~/.zshenv` and what it sources. When one of
those files lies in a folder macOS protects, every new ad-hoc signed build (test host, copy with its own bundle id) is a
new app to macOS: `zsh` blocks in `open()` until someone answers the permission dialog. The command never starts and
only its timeout ends it. The installed app has the permission already.

- See it: `sample <zsh pid>` ends in `source` → `open`; `lsof -p <zsh pid>` names the file that sources the blocked one.
- An app copy: start it with `--env ZDOTDIR=<empty folder>`.
- A test that runs a real command: give `ModelCommandRunner` its own `environment` (`ZDOTDIR`, `HOME`), as
  `SpeechScreenMessageTests` does.

**Why:** on 2026-12-22 Haiku timed out in a test copy although the same command took 4 s in a terminal, two tests hung,
and the owner saw a "would like to access files" dialog from an app he did not know.
