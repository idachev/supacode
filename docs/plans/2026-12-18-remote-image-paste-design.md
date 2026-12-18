# Remote image paste — design

Status: approach approved by the owner on 2026-12-18 (ОП1, through the existing connection).
Contract for the Mac host, the protocol doc, the Android client and the web client.

## Goal

Owner: „искам да мога да пращам картинки от тел клиента към terminal с agent“, working as if he had
pasted them. An image picked or pasted on the phone (or in the web client) shows up in the agent's
prompt as `[Image #N]`, as if it had been pasted on the Mac. Enter is never sent: the owner adds
text and sends it himself.

## Decisions

Said by the owner:

- ОП1: the image travels over the existing WebSocket (relay or LAN), not through an R2 bucket.
- КА1: a gallery button, **and** pasting an image straight into the input field (his words, typos
  corrected: „нека да може и да пейстна картинка в инпут полето направо“).
- КА3: both the Android and the web client, done by a new session in `supacode-remote`.

Proposed to the owner in the same message and not corrected:

- КА4: a host without the capability gets no button.
- КА5: the Mac deletes received images after 7 days.
- ОГ1: a terminal of an ssh worktree answers with an error: its agent cannot see the Mac's files.

Left out, explained to the owner after he asked what it meant: КА2, "Share → Supacode Remote" from
another app.

Builder's calls, from the checks below: one frame per image (no parts), 2 MiB limit, the caches
directory, and bracketed paste only where an agent runs.

## Approaches

| | approach | trade-off |
|---|---|---|
| ОП1 (picked) | the image in one `image.paste` message | no new infrastructure, works over LAN, the image is stored only on the Mac; limited to small files |
| ОП2 | upload to R2 through the Worker, the Mac downloads it | large files and Mac → phone later; needs a bucket, two endpoints, a deletion rule and a deploy, goes over the internet even on one LAN, and leaves a copy in the cloud until deleted |
| ОП3 | put the image on the Mac's clipboard and send Ctrl+V | overwrites the owner's clipboard and races with them; rejected |

ОП1 in parts with acknowledgements was considered: it allows a progress bar and larger files, but
needs upload state, an idle timeout and teardown on every disconnect. A reduced image does not
need it, and one frame keeps its order with the `input` messages sent after it. R2 can be added
later without changing how the image reaches the terminal.

## What was checked (2026-12-18, Claude Code 2.1.352, Codex 0.178.0)

- An image path inside bracketed paste (`ESC[200~` … `ESC[201~`) becomes `[Image #N]` in both, for
  `.png` and `.jpg`, plain and backslash-escaped, also right after other text.
- The same path without the markers stayed text in Claude Code in both tries and in Codex in one of
  two. So the markers are needed.
- One Codex paste during its startup stayed text. The host cannot detect that.
- Frame limits on the path: 32 MiB at the relay and on the host's sockets, 4 MiB from the browser to
  the web client's local server (`web/src/http-server.mjs`).
- `~/.config/supacode` can be a symlink into a settings repository (it is on the owner's Mac), so
  images must not be stored there.

## Design

The wire contract is `docs/remote-access-protocol.md`, "image.paste". The host:

1. Checks the request: attached terminal, not read-only, not an ssh worktree, at most 2 MiB, and
   PNG, JPEG, GIF or WebP by its first bytes.
2. Saves it as `<user caches>/app.supabit.supacode/remote-images/<uuid>.<png|jpg|gif|webp>`,
   directory 0700, file 0600. The name and extension are the host's; nothing in the path comes from
   the client.
3. Writes the escaped path to the terminal through the attachment's stream: inside bracketed paste
   when the tab lists an agent, as plain text otherwise (a program that did not ask for bracketed
   paste would show the markers as garbage).
4. Answers. If the terminal write fails, the saved file is deleted.

Images older than 7 days are deleted at host start and on every save, only files with a name the
host makes. The whole request runs synchronously on the main actor, as `input` does: that keeps the
image ahead of an `input` that follows it.

The clients reduce and re-encode the image before sending, which also drops its location metadata.

## Non-goals

Other file types, files over 2 MiB, Mac → phone transfer, R2, sending an image to an ssh host,
sending from the Mac's own "Remote Mac" window.

## For the builder

Files: `RemoteProtocol.swift` (capability, reply), `RemoteHostRouter.swift` (the `image.paste` case),
new `RemoteImagePaste.swift` (format, store, terminal bytes, errors), `RemoteSnapshotSource.swift`
(ssh lookup), `remote-relay/scripts/phone-sim.mjs` (an `image` mode), `docs/fork.md`.

Inputs most likely to break it, each pinned by a test in `RemoteAccessImagePasteTests`:

1. A tab with an agent gets exactly `ESC[200~<escaped path>ESC[201~`; one without gets the path only.
2. Bytes that are not one of the four formats, or over 2 MiB: `image_invalid`, nothing saved or typed.
3. A terminal that is not attached, is read-only or belongs to an ssh worktree: `image_unavailable`.
4. A caches path with a space: escaped in the terminal, unescaped on disk.
5. Cleanup deletes an old image and leaves a new one and any file it did not name.
