# A stuck renderer must not freeze Supacode

Date: 2026-12-23. Owner: Ivan. Status: ready to build in a new session. He asked for both fixes in one spec:
„за ЗБ2 напиши да оправиш и двете в един спек и ше го пуснем в нова сесия“.

## Intent

On 2026-12-22 the whole app froze for about 17 minutes (20:13 to 20:30) and was started again. One terminal's renderer
thread was stuck, and the main thread then waited for it without a limit. We fix the cause and the way one stuck
terminal takes the app down.

## Goals

- **G1, cause.** A display change, sleep, wake or a moved window never leaves a renderer thread stuck in CoreVideo.
- **G2, containment.** When a renderer or IO thread of one terminal is stuck and holds no shared lock, the main thread never
  waits for it without a limit. The other terminals, the sidebar and quitting keep working.

## Non-goals

- The terminal that showed no prompt until a click. That was an occlusion bug, fixed separately on 2026-12-23.
- The move to Ghostty 1.4.0 (Zig 0.17). It comes with the next merge of `upstream/main`.
- Reviving a stuck terminal. It may stay frozen until it is closed; its zmx session lives on.
- The GTK app and the Ghostty inspector.
- A thread that gets stuck while it holds `renderer_state.mutex` or `draw_mutex`: the main thread takes both locks. The
  thread stuck on 2026-12-22 was in the mailbox handler, where neither is held on purpose. Report it if you find such a path.

## Anti-goals

- Losing or reordering a message that changes state or carries ownership (`resize`, `font_grid`, `change_config`).
  A terminal with the wrong size or a leaked font grid is worse than a short wait.
- Hiding a stuck thread. It must leave a line in the log.

## Facts checked on 2026-12-23

The hang report is `/Library/Logs/DiagnosticReports/supacode_2026-12-22-203024_Ivans-MacBook-Pro.hang` (Ivan's Mac, macOS 27.3).

- Main thread: `GhosttySurfaceView.windowDidChangeScreen()` → `ghostty_surface_set_display_id` → `__ulock_wait2`. The
  report calls the app unresponsive for 1021 s.
- One renderer thread: `CVCGDisplayLink::setCurrentDisplay` → `CVDisplayLink::stop()` → `__psynch_cvwait`, last ran 8733 s
  (2 h 25 min) earlier. The other two renderer threads were idle in `kevent64`.
- `ghostty_surface_set_display_id` pushes into the renderer mailbox, 64 slots, with `.forever`
  (`src/apprt/embedded.zig`, `src/datastruct/blocking_queue.zig`). That the stuck renderer's mailbox was the full one is
  an inference: the report does not link the two threads.
- The cause is known upstream: ghostty discussion #14150, fixed by
  [ghostty-org/ghostty#14691](https://github.com/ghostty-org/ghostty/pull/14691), merged 2026-10-13, commit
  `81598385d608dda4946093d6d6a234d204a2f225`. `CVDisplayLinkStop` waits once for the link's IO thread. CoreVideo does the
  same stop and start on the main thread when a display changes. When a start lands in that wait, a second IO thread is
  made and the stop is never woken.
- Our submodule is at `05dcf887e` (2026-10-12), so it has the earlier #14171 and not #14691. The diff of #14691 passes
  `git apply --check` on top of all five `patches/ghostty/*.patch`.
- `upstream/main` of Supacode has Ghostty at `83fb95624`, which contains #14691. That bump is `00f9c114` and needs Zig 0.17.

## Design

### Part 1: the cause (G1)

1. Add the diff of #14691 unchanged as `patches/ghostty/renderer-display-link-main-thread.patch`. Name the pull request and
   its commit in the commit message. Do not bump the submodule. `scripts/build-ghostty.sh` applies the patch and its hash
   rebuilds the cached framework.
2. Check the three assumptions the diff makes about the host app: surfaces are freed on the main thread
   (`GhosttySurfaceView.closeSurface` does, with `DispatchQueue.main.async`), the main queue runs during normal use, and
   `close` finishes before the thread's `draw_now` is freed (the diff swaps the two `deinit` calls).
3. When the next merge brings Ghostty 1.4.0, this patch is dropped. Say so in `docs/fork.md`.

### Part 2: the main thread never waits without a limit (G2)

There are three ways to block, and all three must be closed:

| Path | Where | Why it blocks |
|---|---|---|
| Main → renderer mailbox | `src/Surface.zig` (focus, visible, resize, font grid, config), `ghostty_surface_set_display_id` | `.forever` on a full mailbox |
| Main → IO mailbox | `Surface.queueIo` → `src/termio/mailbox.zig` | The IO thread itself waits with `.forever` on the stuck renderer's mailbox (`src/termio/Termio.zig`, `stream_handler.zig`), so its own mailbox fills |
| Main → `join` | `Surface.deinit`: `renderer_thr.join()`, `io_thr.join()` | Closing the stuck terminal, or quitting, waits for a thread that never ends |

Recommended shape, in one new patch `patches/ghostty/main-thread-never-blocks.patch`:

1. **An overflow list behind each of the two mailboxes, for main-thread senders.** The send tries `.instant`. When the
   mailbox is full, or the list is not empty, the message goes to the list. The receiving thread empties its mailbox and
   then the list, in order. So the order of the main thread's messages is kept, nothing is lost, and ownership moves as before.
2. **The list stays small.** Messages where only the last value matters (`macos_display_id`, `visible`, `focus`, `resize`)
   replace an earlier one of the same kind in the list. `font_grid` and `change_config` are always kept. Typed input to a
   stuck terminal is kept up to a fixed size; past it, new input is dropped with one log line.
3. **Closing has a limit.** Each thread sets an event when it ends. `Surface.deinit` waits for it for up to 2 s. After that
   it logs an error and leaves the surface's memory and threads behind on purpose: freeing them under a live thread
   would crash. The two seconds are for the whole close, not for each thread.
4. **Senders on other threads keep `.forever`.** Backpressure from the IO thread to the renderer is wanted.
5. **One log line per stuck spell**, when the list is first used, and one when it is empty again. Fixed text, values last.

Search messages come from the search thread, so they stay as they are. Check every remaining `.forever` that the main
thread can reach (`command grep -rn forever src`) and list each one in the report with its verdict, `Surface.zig` search
commands included.

### Ruled out

- **Dropping a message when the mailbox is full.** Simple, but it loses sizes and font grids.
- **A time limit on each push.** The main thread would still stutter for every message to a stuck terminal.
- **Only part 1.** It removes the known cause and leaves any other stuck renderer able to freeze the app.
- **Bumping Ghostty now.** 249 commits and a new Zig version for one fix.
- **Calling Ghostty from a background queue in Swift.** Its surface calls expect the main thread.

## Tests

Red first, each in the patched Ghostty tree:

- Overflow list: order is kept across mailbox and list; last-value messages replace; `font_grid` is never dropped; the list
  empties after the receiver resumes; the input limit drops and logs once.
- A receiver that never reads: 200 sends from the sender's thread return at once.
- Close with a thread that never ends returns within the limit and does not free the surface.

Find out first how to run Ghostty's own Zig tests from this repo: no make target does it today. Try
`mise exec -- zig build test -Dtest-filter=<name>` in the submodule with the patches applied, and write the working command
into `docs/fork.md`.

Then `make test`, `make build-app` and a live check on the installed build with both displays connected:

1. Move the window between the laptop and the DELL 20 times, with output running in three terminals.
2. Let the displays sleep and wake (`pmset displaysleepnow`) 5 times; change the resolution of the DELL once. Ask Ivan first: he may be working.
3. `sample <pid> 1`: no renderer thread is in `CVDisplayLink::stop`.
4. Scrolling and typing feel the same; an idle app uses no more CPU than before.

Never attach `lldb` to the Supacode Ivan runs: it froze the app once.

## Done when

- Both patches are in `patches/ghostty/`, a clean build applies them, and all tests pass.
- The list of `.forever` calls the main thread can reach is empty, or each one left has a written reason.
- The live check passes, and `docs/fork.md` names both patches and when each can go.
- Self-review, Codex review and the clean-code pass are done in the order of `.claude/rules/clean-code-last.md`.

## Open for the builder

- If the overflow list needs more than about 300 lines of patch, stop and ask Ivan: part 1 can ship alone.
- Offering part 2 to Ghostty upstream is Ivan's choice. Do not open an issue or a pull request without him.
