---
name: isolated-remote-live-check
description: Read before a live check of a remote-access host change: how to run it against a second Supacode without the relay, and two facts that surprised.
paths:
  - "supacode/Features/RemoteAccess/**"
---

# Live check of the remote host without the relay

The recipe for a second Supacode is in `docs/fork.md` ("How to verify"). To keep it off the relay, so no
test Mac shows up in the phone's list for 30 days:

- In `<home>/.config/supacode/` write `remote-access.json` with `"relayURL":"wss://127.0.0.1:9/host"`,
  any `hostKey` and `"lan":true`, `remote-client-key.txt` with `127.0.0.1/<random key>`, and
  `routes.json` with a scratch git repository in `local`.
- Find its port with `lsof -nP -a -p <pid> -iTCP -sTCP:LISTEN` and connect to
  `wss://127.0.0.1:<port>/lan` with that key (certificate check off). `tab.new`, `attach` and `input`
  then drive real `claude` and `codex` sessions.

Two facts from the `image.paste` work (2026-12-18):

- Codex is not in a tab's `agents` before its first prompt, so a rule "only where an agent runs" misses it.
  To know what a program expects, follow its terminal modes: the zmx snapshot carries them.
- `~/.config/supacode` can be a symlink into a settings repository. Do not store caches or user data there.
