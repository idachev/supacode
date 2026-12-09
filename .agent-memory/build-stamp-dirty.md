---
name: build-stamp-dirty
description: Read before a build Ivan will install or copy: About shows `<sha>-dirty` when the tree had any change or untracked file at build time
---

# The app's build stamp says `-dirty` for any uncommitted file

`scripts/stamp-build-info.sh` writes `SupacodeBuildCommit` into `Info.plist` as the short HEAD sha,
plus `-dirty` when `git status --porcelain` is not empty at build time. An untracked file counts
(ignored files such as `tmp/` do not).

Commit everything first, then run `make install-dev-build`. Check the stamp with
`/usr/libexec/PlistBuddy -c "Print :SupacodeBuildCommit" /Applications/supacode.app/Contents/Info.plist`.

**Why:** on 2026-12-09 a build made while two new rule files were still uncommitted showed
`620e21da-dirty` in the app, and Ivan asked for a rebuild from the commit.
