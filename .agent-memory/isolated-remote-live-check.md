---
name: isolated-remote-live-check
description: Read before a live check of the remote host or the Remote Mac window: how to run a second Supacode apart from the real one, and facts that surprised.
paths:
  - "supacode/Features/RemoteAccess/**"
  - "supacode/Features/RemoteClient/**"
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

**Give the copy its own bundle id first** (recipe in `docs/fork.md`, "How to verify").
`CFFIXED_USER_HOME` does not isolate `UserDefaults`, where the sidebar order and pins live
(`SidebarKey`). **Why:** on 2026-12-18 test copies wrote into the owner's real domain: the last Remote Mac
held the test host's id. His sidebar state was intact, probably because his running app wrote it back.

The Remote Mac window needs a relay, and a local one is enough: `wrangler dev` in a folder with a copy
of `wrangler.example.jsonc` (`main` as an absolute path, `compatibility_date` no newer than the installed
`workerd`) and `.dev.vars` with `HOST_KEY_SHA256` and `CLIENT_KEY_SHA256`. The host's `relayURL` is
`ws://127.0.0.1:<port>/host`, the client's key file `http://127.0.0.1:<port>/<key>`. Use two app copies,
the host with `SUPACODE_REMOTE_HOST_ID`.

Two facts from the `image.paste` work (2026-12-18):

- Codex is not in a tab's `agents` before its first prompt, so a rule "only where an agent runs" misses it.
  To know what a program expects, follow its terminal modes: the zmx snapshot carries them.
- `~/.config/supacode` can be a symlink into a settings repository. Do not store caches or user data there.
