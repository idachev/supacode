# Read the agent's last message aloud

Date: 2026-12-22. Owner: Ivan. Status: approved to build. He asked for a spec with a review and then a direct
implementation, without another approval round.

## Intent

Ivan runs many agents and often follows them from the phone. He wants to hear an agent's last message instead of
reading it: on the Mac, in the Remote Mac window, in the Android app and in the web app.

His requirements, in his order:

1. The voice is Moni's `bgmtts3-fast` from Hugging Face (https://huggingface.co/monydochev/bgmtts3-fast, named by the owner),
   the light and fast model for slow devices, first male voice. It reads Bulgarian and English.
2. The last message is found in the most deterministic way there is. Only when that is impossible, Haiku extracts it.
3. The work is done on the server (the Mac that runs the agent): remote clients get text that is ready to speak and,
   best of all, the finished audio, which they only fetch and play.

## Goals

- One action, "Read Last Message", for a terminal tab. The same action stops the reading.
- The first sound in under 1 s on the Mac and under 2 s on the phone over the relay, once the message is prepared.
- A long message starts to play before all of it is synthesised.
- Text and sound never leave the Mac except to the owner's own clients (over LAN or through his own relay, which
  he trusts with every terminal byte already). The Haiku fallback is the one exception.

## Non-goals

- Reading by itself when a turn ends. The owner starts every reading.
- Following a message live while the agent writes it, voice input, a voice or speed picker, voices on the phone itself.
- Any host that is not a Mac with Supacode.

## Anti-goals

- Reading the wrong message (another session, an older turn, a subagent) is worse than an error.
- Reading code blocks, tables of paths or hashes character by character.

## Facts checked on 2026-12-22

- Model repository `monydochev/bgmtts3-fast` is public and not gated, revision `d1e139655191155836dcff0b7070c0538a0cce2c`.
  The voice model is CC BY 4.0 (attribution needed: Glas BG / BRAIN++, based on Kartoffel-TinyVoca-v0.4 by Sebastian Bodza), the package and
  the stress model are MIT. The four files we need, with their SHA-256:
  - `bgmtts3_fast-0.2.0-py3-none-any.whl` `0426ca534665e61dacb89273a78bc2ac329a17a52a0de6be7bd53c409086ee29`
  - `text.q8.onnx` `e1b1597c7e5c7dc8714997986f54ca3e9fa1b2b8c925c320777a8cbbbcd02fc5`
  - `sound.q8.onnx` `8d46cbe972de16e656fe47c2040e491312543a26ad1943247d30c669e6361e49`
  - `stress_small.onnx` `608529df8a9050bb18e2c2ba586b0d5bc7aa095ad91cf0c470b20d3cfef6f5c8`
- `from bgmtts3_fast import TTS`; `TTS(model_dir=<folder>, small=True, threads=4)`, then `stream(text, voice="man")` gives float32
  mono at 24 kHz, sentence by sentence. The first male voice is `man`.
- Measured on Ivan's Mac, 3 sentences of agent text, 25.7 s of sound: small copy with 4 threads: load 0.37 s, first sentence
  0.24 s, all 0.81 s; the full copy: 0.70 s and 1.44 s. The small copy (33 MB) is the one to use. AAC at 48 kbit/s mono, made
  with the system's `afconvert`, was 155 KB for the same length.
- The model reads English too. With `espeak-ng` it uses English sounds; without it Bulgarian ones. It is not installed now and is optional.
- `uv` is at `/opt/homebrew/bin/uv`.
- The sibling model `bgmtts3` sometimes returned a piece of only `NaN`, or silence, without an error (transurfing
  `docs/narration.md`). Not seen in `bgmtts3-fast`, but the same check costs nothing.
- Claude Code writes `~/.claude/sessions/<pid>.json` with `sessionId`, `cwd`, `procStart` and `kind` for a running
  process. Its transcript is `~/.claude/projects/<any>/<sessionId>.jsonl`: one line per content block, blocks of one message
  share `message.id`; `isSidechain` marks subagents, `isApiErrorMessage` marks API errors.
- Codex writes `~/.codex/sessions/**/rollout-*-<session id>.jsonl`; `event_msg` lines with
  `payload.type == "task_complete"` carry `last_agent_message`.

## Approaches

**Finding the message**

- **A. From the agent's own transcript (chosen).** Exact text, no model, works for a hibernated terminal.
- B. From the terminal screen: line wrapping, the TUI frame and scrolling lose text. Kept only as the input of the fallback.
- C. A `Stop` hook that sends the text through the terminal: misses sessions that nothing reads, and long texts.

**Running the voice**

- **A. A Python helper process on the Mac, started through `uv` (chosen).** It uses Moni's package as published, with
  its text rules (numbers, abbreviations, stress). Needs `uv`.
- B. The browser worker of the model's demo in a hidden `WKWebView`: no Python, but a web page inside the app that must be served
  cross-origin isolated, and a second copy of the text rules.
- C. ONNX Runtime linked into the app with the text rules ported to Swift: about 2,000 lines to port and keep in step.
- Synthesis on each client: ruled out by requirement 3.

**Getting the sound to a client**

- **A. The client asks for numbered parts (chosen).** The first part plays while the next is fetched; stopping is not asking.
- B. The host pushes everything: a slow phone gets sound it may never play, in front of the terminal output.

## Design

### 1. Which agent session is in the terminal

`AgentSessionLocator` (host, off the main actor), first match wins:

1. **The process that holds the terminal.** `TerminalSessionProbe` already reads the foreground process group. For
   each pid of that group, the leader first, read `~/.claude/sessions/<pid>.json` (under `CLAUDE_CONFIG_DIR` when the process
   has it) and accept it only when `pid` matches, `kind` is `interactive` and `procStart` equals the process's start
   time (pid reuse). `procStart` is in UTC (`Tue Dec 22 08:18:48 2026` for a process that `ps` shows at 10:18:48 local time). This also works when every hook event was lost.
2. **The pane's stored record** `TerminalContentState.agentSession`, when its agent is `claude` or `codex` and nothing contradicts it:
   the terminal is at its prompt (the agent has ended), or the foreground group holds a process of that same agent
   and no other agent. For Codex the rollout file must also have changed since that process started. A `claude` process that step 1 could
   not resolve, another agent, or two agents in the group: the record is refused.
3. Nothing: the fallback in section 3.

An ssh worktree always takes the fallback: its transcripts are on the other machine.

### 2. The last message, without a model

`LastAgentMessage` reads the transcript backwards in blocks, so an 8 MB file costs a few milliseconds.

Only the **current turn** counts: from the last prompt of the user to the end. An older turn is never read in its place.

- **Claude:** start at the last main-chain line (`isSidechain` not true) and follow `parentUuid` back, so an abandoned branch is not
  read. The turn starts at the last `user` line that is a prompt (not a tool result, not `isMeta`). In it take the last assistant message
  with non-empty text (`isApiErrorMessage` not true) and join the text blocks of that `message.id` in file order. A newer unanswered
  `AskUserQuestion` is added as the question followed by its option labels, because then the question is what the agent last said.
- **Codex:** `last_agent_message` of the turn's `task_complete`; during a running turn, its last assistant message.
- During a running turn this is the newest finished text of that turn. A turn without text gives `speech_no_message`
  ("the agent has not written anything in this turn yet").
- `isComplete` is a result of the reader: Claude `stop_reason == "end_turn"` or an open question, Codex `task_complete`.
- Unknown line types are skipped. A half-written last line is ignored.
- The message id is `<session id>:<message.id>`, for Codex `<session id>:<turn id>:<line ordinal>`.

### 3. The fallback

Only when there is no transcript to read: an ssh worktree, an agent other than Claude and Codex, or a session that section 1 could
not name. A transcript that exists but fails to parse, or a turn without text, is an error and never starts the fallback.

- Capture the terminal (`ZmxRemoteStream.captureOnce`), keep the last 150 rows, number them, and ask Haiku only for the first and last row number of the
  agent's last message, or `NONE`. The Mac cuts those rows out itself, so the model picks a passage and never writes text.
- Refuse a reply that is not two valid row numbers. Strip the agent's frame characters and join wrapped rows.
- `AgentInputClassifier`'s runner takes at most 8,192 bytes in and 256 bytes out, and writes its input before the timeout starts. Move it to a
  shared type with limits per caller, input written concurrently with reading, and one timeout for the whole run. Keep its flags
  (`--model haiku --safe-mode --tools ''`, no session persistence) and the rule that the screen is data, never instructions.
- It runs only when someone asks to read, never in advance, one at a time per host. The client shows that the text is approximate (`source: "screen"`).
- This sends screen content to the owner's Claude account, as `suggest` and the input reminders already do. The settings section says so and has a switch
  for it (default on, because the owner asked for the fallback).

### 4. Text ready to speak

`SpeakableText`, a pure function from Markdown to plain text:

| In the message | Spoken |
|---|---|
| fenced code block | „Има код.“ once per block |
| inline code | its text; a path becomes its last component |
| link | its label; a bare URL becomes „линк“ |
| heading, list item | its text, ended with a full stop when it has no end mark |
| table | each row as its cells joined with commas; the separator row is dropped |
| commit hash, UUID | dropped |
| emphasis marks, HTML tags, emoji | dropped |

The package switches the voice on tags such as `[мъж]`, `[ WOMAN2 ]`, `[жена3]`, `[женски]` (`_VTAG` in its `tts.py`: any case, inner spaces). As the last
step every square bracket is dropped, so no message can switch the voice. Text over 20,000 characters is cut at a sentence and ends with
„Съобщението продължава на екрана.“

### 5. The voice helper

- `Resources/speech/speak.py`, one long-lived process, started on the first need and stopped after 10 idle minutes. JSON lines on
  stdin and stdout.
- **Install** (the button of section 9): download the four files listed above from the pinned revision, check each SHA-256, and create a private Python
  environment with `uv` from a committed lock file with hashes for every direct and transitive dependency. All of it goes to
  `~/Library/Application Support/Supacode/speech/<version>/`, built in a temporary folder and moved into place when a test sentence was
  synthesised. "Ready" means that it works without a network.
- **Run** that environment's own `python -I speak.py`, never `uv run`: no network, working directory = the speech folder, and a clean environment
  with only `HOME`, `TMPDIR`, `LANG` and `PATH=/usr/bin:/bin:/opt/homebrew/bin` (for `espeak-ng`). No keys and no worktree settings reach it.
- Sentences are grouped into parts: the first part is one sentence, later parts up to about 15 s of sound. Each part is an
  `.m4a` (AAC, 48 kbit/s, mono, 24 kHz) made with `/usr/bin/afconvert`.
- The work is queued part by part. What the owner asked for goes before preparation, so a long preparation never holds him up. A preparation whose message
  is no longer the last one is dropped.
- A sentence with `NaN` or more than 2 s of silence inside is made again, up to 3 times. If it still fails, the reading stops with
  `speech_failed` ("the message could not be read to the end"): a skipped sentence could turn the meaning around. Nothing incomplete is cached as complete.
- A part has 20 s. A helper that crashes or hangs is killed and started again once per request.

### 6. Preparation and cache

- When an agent turn ends (`idle` or `awaitingInput` after the debounce) and the reader says `isComplete` (section 2), the host prepares the text and the
  **first part**. `PostToolUse` also reports `idle`, so the transcript decides. The later parts are made when the first is asked for;
  at 0.03 s of work per second of sound they stay ahead of the listener.
- Preparation is on only with the setting "Prepare agent messages for reading" (default on once the voice is installed) and never downloads the voice.
- Cache: `~/Library/Caches/<bundle id>/speech/<key>/`, key = SHA-256 of the spoken text, voice, model revision and
  helper version. Files older than 7 days go; above 200 MB the oldest go first.

### 7. Protocol

All additive, `v` stays `1`. New capability `speech` in `hello.caps`. First write it in `docs/remote-access-protocol.md`.

- client → host `{"t":"speech.get","id":21,"contentId":"…"}`
- host → client `{"t":"speech.get","id":21,"contentId":"…","speechId":"<reading id>","messageId":"…","source":"transcript|screen","text":"<text ready to speak>"}`
- client → host `{"t":"speech.part","id":22,"speechId":"<reading id>","index":0}`
- host → client `{"t":"speech.part","id":22,"speechId":"<reading id>","index":0,"mime":"audio/mp4","seconds":3.2,"b64":"…","last":false}`.
  The host answers when that part is ready, so the client may ask for one part ahead. At most two waiting parts per connection.
- `speechId` is a random id for one reading: the text and its parts never change under it. The cache key stays inside the Mac.
- A reading may be asked for any terminal that `list` shows, attached or not. It belongs to the client key, not to the connection, so the client goes
  on with the same `speechId` after a LAN ⇄ relay switch. It ends 10 minutes after its last request, or with
  client → host `{"t":"speech.stop","id":23,"speechId":"…"}` (answered with the same frame).
- At most 8 open readings per host; the oldest ends first. Two equal requests share the work.
- Errors use `error` with `code`: `speech_no_message`, `speech_not_installed`, `speech_unavailable` (`uv` missing, download
  failed), `speech_failed`, `speech_invalid`.
- A part stays under 512 KB before base64, below the 2 MiB that `image.paste` already sends through the relay.
- Each tab in `list` gets `canSpeak` (boolean): the tab lists an agent or has a stored agent session. Absent means false.

### 8. Clients

Common: a speaker button on the open terminal, shown when `canSpeak` and the capability is there. States: idle, preparing, playing (the
button is Stop), error text. One reading at a time per app; starting another stops the first. A reading goes on when the
owner switches tabs.

- **Mac, local terminal:** button in the tab strip, menu item, command palette entry and a default shortcut (the builder picks a free chord and
  adds it to `AppShortcuts`), all with tooltips. Works for hibernated tabs. The button reads its state from `TerminalTabChrome`, never from the layout reducer.
- **Remote Mac window:** the same button and shortcut, through the protocol.
- **Android** (`supacode-remote`): button in the terminal's top bar; audio focus is taken, so music pauses; playback goes on with the screen off. Today
  `onStop` drops the connection unless notifications keep it, so reading needs its own media playback service that holds the connection until the reading ends.
- **Web** (`supacode-remote/web`): the same button; one audio element is unlocked by the tap, because iOS Safari refuses sound that starts later.
  Another page that takes over the local server, or a host switch, stops the reading and late answers are dropped.

### 9. Installing the voice

Settings → Developer (where the agent settings are, `DeveloperSettingsView`), new section "Read aloud": state (not installed / downloading / ready / error), an Install button, the preparation switch, the model's attribution line and an optional hint when
`espeak-ng` is missing with the command `brew install espeak-ng`. The Mac's first "Read Last Message" without a voice opens this
section. A remote client gets `speech_not_installed` with a message that says to install it on the Mac.

### 10. Privacy and logs

- The message text is never logged: only ids, lengths, durations and error causes, through `SupaLogger`.
- Cache folders are mode 0700. The helper's stderr is not logged as is, because it may hold message text.
- `supacode-remote` is public: no message texts, hosts or keys in its tests or docs.

## Added on 2026-12-22, after the first samples

- **Code and tables are told, not skipped.** Ivan wants the message told as a person would read it to someone: for a table,
  that there is one and what is in it; for code, what it does. Haiku describes only those blocks, as JSON by block number,
  and the Mac puts the descriptions in their place, so the agent's own sentences stay exact. This sends messages with code
  or tables to the owner's Claude account (a second exception to "text never leaves the Mac"), with a setting, on by default.
- **Voice and pace** (Ivan, from the samples): the third male voice (`man3`) at 1.65. The pace is a setting on the Mac,
  1 to 2, and holds for every client.
- **Stress marks** come from `stress_small.onnx`, the same file as the published small `bgmstress` model.
- An open `AskUserQuestion` without text of its own is read after the last text of the same turn.
- `speech_busy` is a code of its own for too many waiting requests.

## Order of the work

1. Host: locator, last message, speakable text (pure, tests first).
2. Host: helper, download, cache, preparation; Mac button and settings.
3. Protocol document, router messages; Remote Mac window.
4. Android and web in `~/develop/personal/supacode-remote`, by that repository's own rules.
5. Live check: Mac, Remote Mac window, Android emulator and web against the real host.

## For the builder

Files: `supacode/Features/Terminal/BusinessLogic/TerminalSessionActivity.swift` (add the foreground pid),
`supacode/Features/RemoteAccess/` (`RemoteHostRouter`, `RemoteProtocol`, `RemoteSnapshotSource`), `supacode/Features/AgentPresence/AgentInputClassifier.swift`,
`supacode/Features/RemoteClient/`, `SupacodeSettingsShared/App/AppShortcuts.swift`, `SupacodeSettingsShared/Models/GlobalSettings.swift`,
`docs/remote-access-protocol.md`, `docs/fork.md`; new code in `supacode/Features/Speech/`.

Not taken from the review: end-to-end encryption of speech through the relay. The relay is the owner's and carries the whole terminal already.

Five inputs most likely to break it, each with its test:

1. A subagent wrote after the last main message → the main message is read (transcript fixture with `isSidechain`).
2. The pane's stored session is old and another Claude runs there → the session of the running process is read (locator test with a stale record).
3. One message spread over thinking, text and tool lines, and a cut last line → the joined text (transcript fixture).
4. A message that is mostly code, a table and links → no code, no URL spoken (table-driven `SpeakableText` test).
5. The helper returns `NaN` or dies in the middle → the sentence is retried, the request ends with sound or `speech_failed`, never hangs (fake helper).

Left to the builder: names of types, the shortcut chord, exact layout of the button, how parts are joined for gapless playback.
