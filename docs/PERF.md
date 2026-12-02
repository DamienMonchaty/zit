# Performance

Measured, never supposed: the three "obvious" causes under *Wrong, measured*
below were all wrong.

## Ceilings

Checked before every delivery, on a repository of a few thousand commits
opened in a fresh window and left alone.

| What | Ceiling | Last measured |
|---|---|---|
| RSS, settled | 64 MB | 56 MB |
| Peak RSS (VmHWM), start-up included | 96 MB | 71 MB |
| Private_Dirty — Zit's own memory | 40 MB | 16 MB |
| CPU while idle, window focused | 0.5 % — the goal is 0 | 0.07–0.10 % |

`scripts/measure.sh` checks them and fails when one is over. Last run:
2026-10-29, ReleaseSafe, a clone of a ~3,000-commit repository **on disk**,
warm picture cache, read 70 s after opening, two runs.

Private_Dirty moves with the moment it is read: 16.8 MB at 45 s, 8 MB at
70 s in the same run, once the first fetch, the pull requests' list and a
trim have gone by. Compare builds read at the same moment.

Idle is now the watcher (`src/git/watch.zig`): nothing is read until inotify —
ReadDirectoryChangesExW on Windows — says something changed, and a 30 s
poll is the net under it. What is left,
0.8 wake-ups a second, is not Zit's: 0.6 on the main thread inside SDL's
event wait — the only timer Zit sets is that 30 s one — and 0.2 on a pool
thread, about one tick in 30 s. 361 watches on that repository (its 354
folders that git does not ignore, and `.git`'s few), against a limit of
524,288 here; past `fs.inotify.max_user_watches`, and on macOS, it is the
old 0.7 s poll, still without frames for a status that did not change.

## Windows (2026-11-01)

The first numbers there: an Intel Core i7-1185G7 under Windows 11,
ReleaseSafe, a clone of a 1,039-commit, 2,300-file repository,
`scripts/measure.ps1` read 40 s after opening for 60 s, window focused, two
runs of each build, alternated.

| Build | Idle CPU | Wake-ups/s | Working set | Commit |
|---|---|---|---|---|
| The 0.7 s poll (as it was) | 21–27 % | 37–61 | 107–115 MB | 161–164 MB |
| ReadDirectoryChangesExW, the 30 s net | 0.46–0.77 % | 0.9–1.5 | 97–99 MB | 156–158 MB |

The poll was the cost: one status read is 339 ms there
(`zig build bench`, `status`), 118 ms once `git status` has written fresh
stats into the index — against 4–5 ms on Linux. What is left is mostly the
30 s net: 118 ms every 30 s is 0.4 %, at the ceiling. With no repository
open, one run: 0.95 %, 63 MB working set.

The events are sorted as inotify's are, with two more rules, both taken from
GitComet's monitor. A folder's own "modified" is dropped: its times move
with every name in it — `.git`'s with every lock file git makes — and each of
those comes as its own event. FETCH_HEAD is not a change, on Linux either:
every fetch rewrites it, one that moves no ref too.

**16 MB of commit a thread.** Zig's `std.Thread.spawn` commits a thread's
whole stack on Windows, 16 MB by default: a program with one thread is
17.4 MB of commit with it and 2.3 MB with a 1 MB stack, for the same working
set. The watcher's thread asks for 1 MB; every other thread Zit starts still
commits 16.

A run measured while a build was compiling beside it read 2.6 % and 66
wake-ups a second: a busy machine preempts Zit's threads, and each
preemption is a context switch. Measure on a quiet one.

## Method

1. **Measure.** `scripts/measure.sh [binary] [repository] [idle s]` runs Zit
   with a throwaway config and cache and reads `/proc`: RSS and VmHWM in
   `status`, Private_Dirty in `smaps_rollup` (RSS counts shared pages —
   the GPU driver's, the fonts — that are not Zit's to save), and the
   process's ticks in `stat` over the idle window. On Windows,
   `scripts/measure.ps1` reads the same from the kernel: working set (the
   RSS), private working set, commit, CPU time and every thread's context
   switches; `-Focus` puts the window in front, `-Renderer` picks SDL's
   renderer. `CACHE=dir` keeps the
   picture cache between runs, `SETTLE=s` waits longer before measuring.
2. **Where the time goes.** `scripts/profile.sh [repository] [samples]`
   samples every thread's stack with `eu-stack` on an unstripped build and
   counts the frames: who is busy, and inside what. No perf on this machine;
   no root needed.
3. **Compare variants.** `zig build bench -- [repository] --save before.txt`,
   change something, `zig build bench -- [repository] --vs before.txt`.
   Times the history read, the graph layout, the status read, 50 commits'
   diffs and the lexer over their lines, with no window; median of up to 200
   runs after one warm-up, Zig-side allocations counted (libgit2's mallocs
   are not). `-Doptimize=ReleaseFast` compares release modes the same way.
   **Two runs of the same build differ by up to 15 %** on this machine (a
   desktop session running beside it): run three times, and a change that
   does not beat that has not been shown to do anything.
4. **Release without safety.** `SDL_VIDEODRIVER=dummy zig build test
   -Doptimize=ReleaseFast` — undefined behaviour ReleaseSafe traps on runs
   on there. Then a **Debug build run for a minute on a real repository**
   (`-Doptimize=Debug`): it has the stack traces, the leak check and dvui's
   warnings the tests do not reach (see the crash below).
5. **In this order:** simpler architecture, then a better algorithm, data
   structure, fewer allocations, fewer copies — profiling and benchmarking
   to choose — then the hot path, SIMD last.
6. **Write down what failed, with its numbers**, below.

Measure on a copy of a repository: Zit fetches in the background, and a run
on a real one fetched into it (4,385 → 4,836 commits during one measurement).
And keep the copy on disk, not in `/tmp`: on tmpfs a mapped file's pages are
counted as the process's own dirty memory — 12 MB of git's pack index and
packs showed up as Zit's until the clone moved (`.zig-cache/measure/`).

## Files touched, not changed (2026-11-01)

libgit2 tells a file unchanged by its stat info matching the index's;
where it does not, it reads and hashes the file — through the line-ending
filter, with `core.autocrlf` — and, unlike `git status`, writes nothing
back, so the next read hashes it again. Every file whose times moved without
its content did costs that at every read, for as long as nothing else
rewrites the index.

A clone of a 1,039-commit, 2,300-file repository on Windows (i7-1185G7),
every tracked file `touch`ed, `zig build bench`, three runs:

| Case | Median |
|---|---|
| `status`, the repository's index | 4,323–5,211 ms |
| `status, kept` — `git.StatusCache` | 119–169 ms |

The app on it, idle, `scripts/measure.ps1`: develop keeps a core busy — 99–101 %
CPU, the 0.7 s poll asking again before a read ends. With the cache, 5.9–6.3 %
with the window in the background (a 150 ms read every 3 s), the same private
memory (85–87 MB against 80–91).

`git.StatusCache` keeps the stats a read refreshed in a copy of the index —
GitComet's approach; the repository's index is never written. The copy is a
file in Zit's cache, given the repository index's own modification time:
libgit2 times its racily-clean check by the file an index was read from, so
an in-memory index would call nothing racy. It is copied again when the
repository's index is rewritten (its size, time or inode moves).

Tried first: keeping the repository open between reads with the copy set
on it. Same times, but 26 MB more private memory — its object cache and pack
windows, kept for nothing a read needs. Each read opens it again, as before,
and only the copy is kept.

On a clone with fresh stats, nothing to gain: `status` and `status, kept`
both 125 ms.

## Bench, 2026-10-29: git/git

A clone of git/git (85,906 commits, 324 MB of `.git`), ReleaseSafe, Intel
Core Ultra 7 155H.

| Case | git/git | 3,866 commits |
|---|---|---|
| history | 993 ms | 103 ms |
| graph layout | 7.4 ms | 0.9 ms |
| status | 16 ms | 5 ms |
| 50 commits' diffs | 322 ms | 79 ms |

`scripts/measure.sh` on git/git, the picture cache kept from a first run: 79 MB
RSS (96 MB peak), 43 MB Private_Dirty, 0 % idle CPU, 0.3 wake-ups/s. With an
empty cache the first minute is not idle — 24 % CPU — while hundreds of
authors' pictures are fetched.

The history is 10× slower for 1.3× the commits shown because the revwalk
sorts `TOPOLOGICAL | TIME`: libgit2 walks all 85,906 commits before it hands
back the first one. Sorting by time alone would not stream either:
libgit2 walks everything first for any order but none (`revwalk.c`,
`limited`) — this said it would stream, until the code was read
(2026-11-01). And no order at all would put a commit dated before its
parent (clock skew) first and break the lanes.

**Done (2026-11-28):** Zit walks it itself — newest first by a queue on
commit time, stopping at the 5,000 shown — then puts those 5,000 in
topological order among themselves, the walk's order breaking ties
(`dateOrder`, `topoWithin`). git/git's history read, three runs:
**934.6 → 10.4–11.0 ms**. The order is the one it replaces: its 5,000
commits are `git rev-list --date-order`'s first 5,000, every one in the
same place. A commit dated before its parent still goes above it (a test).
The author filter keeps libgit2's walk: joining the kept commits up relies
on its order, over up to 400,000 commits.

## Bench, 2026-10-28

A clone of a 3,171-commit repository, clean working tree.

| Case | ReleaseSafe | ReleaseFast |
|---|---|---|
| history (revwalk, refs, stashes…) | 45 ms | 35 ms |
| graph layout | 0.8 ms | 0.3 ms |
| status | 4 ms | 3.4 ms |
| 50 commits' diffs | 57 ms | 49 ms |
| lexer over those diffs | 7 ms | 4 ms |

The safety checks cost 15–60 % on these, most on the Zig-side code (the graph,
the lexer), least where libgit2 does the work. Zit ships ReleaseSafe; that is
the price of a crash being a message instead of corrupted memory.

## The poll, taken apart (2026-10-28)

Three builds, three runs each, idle CPU 40–70 s after opening, lowest run:

| Build | Idle CPU |
|---|---|
| Status every 0.7 s, a frame for every read (as it was) | 7.0 % |
| … no frame when the status did not change | 2.2 % |
| … and the poll every 60 s | 0.4 % |
| inotify watcher, 30 s net (shipped) | 0.03 % |

The frames cost more than the reads: one `git status` is ~4 ms (bench), but
each read that landed started a frame, and a second for the widgets whose
size moved. Both changes are kept: the watcher's own signals also land on
reads that find nothing.

The first runs of this set disagreed wildly — 15 %, then 7 % for the same
build — and two died at start-up: builds were compiling beside them, and the
window opens on a desktop someone is using. Hence the lowest of several runs,
and `measure.sh` printing wake-ups a second as well, which moves less.

An earlier series measured 1.0 % for the first build, 15 s after opening:
inside the window where the first fetch runs. Measure after it — 40 s.

## A crash the suite did not catch (2026-10-29)

`integer overflow` two seconds after start, every time, on one repository —
not in 140 tests, not in ReleaseFast. `askCi` counted the commits and the
requests' heads it asks CI about into `var n = @min(len, CI_COMMITS)`, and
against a comptime constant `@min` narrows: `n` was a `u6`, and 40 commits
plus the requests went past 63 on a repository with enough of them open,
once their list arrived. The tests never list requests; the release build
only showed `stack tracing is disabled`, and the unstripped one, timed
differently, did not crash at all.

What found it: a **Debug build run on the real setup** (`-Doptimize=Debug`
— symbols and a stack trace), which pointed at the line in one go, and also
flagged a tag dvui saw twice and a map never freed at exit. Add to step 4:
before a delivery, a Debug run of a minute on a real repository, not only
the tests.

## Memory, taken apart (2026-10-29)

Where it goes, `/proc/<pid>/smaps` by mapping, 45 s after opening:

| | RSS | Zit's own (dirty) |
|---|---|---|
| Floor — no repository open | 33 MB | 16 MB |
| of which the Vulkan driver, the binary | 9 + 8 MB | 0 |
| A ~3,000-commit repository open | 61 MB | 30 MB |
| of which git's pack index and packs, mapped | 14 MB | 0 — page cache, shared |

Renderers, same repository, same moment: SDL's GPU renderer 61 MB / 30 MB
dirty (peak 77), Vulkan 71 / 37 (86), OpenGL 123 / 44 (140) — 40 MB of it
Mesa's gallium and 14 MB LLVM, its shader JIT — software 142 / 64 (156). The
order stands: GPU, then Vulkan, then OpenGL.

On Windows (2026-11-01, Intel Iris Xe, a clone of a 2,300-file repository,
`SDL_RENDER_DRIVER` set for each, two runs, the window focused; the
graphics DLLs loaded checked against the one asked for):

| Renderer | Working set | Private working set | Commit | Wake-ups/s |
|---|---|---|---|---|
| Direct3D 11, SDL's default | 104–111 MB | 74–81 MB | 159–166 MB | 31–36 |
| **Direct3D 12** | 82–92 MB | 48–50 MB | 122–124 MB | 16–19 |
| SDL's GPU renderer (on Direct3D 12) | 94–106 MB | 60–62 MB | 134–135 MB | 13–14 |
| Vulkan | 165–170 MB | 74–76 MB | 145–148 MB | 87–88 |
| OpenGL | 131–137 MB | 47–48 MB | 112–113 MB | 82–84 |

Direct3D 12 first, then 11 where there is no 12. Its pixels are 11's: 0
of 315,000 sampled differ in a capture of each. CPU is no guide here: the
0.7 s poll's status reads were most of it, the same ~18 % for every one.

What changed, each measured at 45 s:

- **The history's arena: 8.1 MB → 1.15 MB** for 2,998 commits whose live
  content is about 1.1 MB. Each `Commit` carried a fixed eight-slot array of
  parents, 160 of its 256 bytes, when almost every commit has one: now a
  slice in the arena, 112 bytes a commit. The list grew in the arena, so
  every buffer it outgrew stayed there: it grows on the heap now and is
  copied in once, at its size. An author's name and address are stored once
  however many commits (106 KB on that history). Bench: the same time,
  62–66 ms both ways.
- **256 KB of thread-local storage per thread, gone.** `std.options.
  signal_stack_size` — the stack a segfault's trace prints on — is a
  `threadlocal` array, and glibc reserves and zeroes static TLS for every
  thread in the process, SDL's and the GPU driver's too, at the top of each
  thread's stack: about 280 KB of each thread's RSS. Kept in Debug; release
  builds are stripped and could not print the trace.
- **16 MB of commit per thread, on Windows (2026-11-01).** Windows commits
  a thread's whole stack when it starts, and std gives each 16 MB: a
  program with one thread is 17.4 MB of commit with it and 2.3 MB with
  1 MB. std's pool — the history, status and GitHub reads — runs with 4 MB
  stacks on Windows now, and the thread waiting on an editor or terminal
  Zit opened with 64 KB. A copy of a 2,300-file repository, the same 10
  threads: 161–166 MB of commit before, 124–132 MB after. Linux only
  reserves a stack, so nothing changes there.
- **A fixed `mmap` threshold** (`M_MMAP_THRESHOLD`, 128 KB): glibc's moves up
  to the last large block freed, and the next large blocks then come from
  the heap, where a free returns nothing until a trim.
- Diff lines, blame lines and a whole file's lines are allocated at their
  count — libgit2 knows each hunk's — instead of grown in an arena.
- The split diff's row buffer gives its room back once a smaller diff
  replaces a big one.

Together: RSS 61 → 55–56 MB, Zit's own memory 30 → 24 MB, peak 77 → 69–70 MB.

Checked, and nothing to do:

- dvui gives its frame arenas back a tenth at a time (it resets each to
  90 % of its capacity every frame), so a peak goes within a few dozen
  frames — of frames drawn: at rest there are none, and a peak stays until
  something moves. This said a peak does not stay (corrected 2026-11-01).
- What programs print is capped — 8 MB of output, 8 KB of errors — and so
  are the history (5,000 commits), the requests listed (100) and the recent
  repositories. New caps: a diff of a file over 16 MB is shown as binary
  rather than read (libgit2's default is 512 MB); a picture download stops at
  1 MB, the size it is read back at.
- Undo is git's reflog, on disk: nothing to compress. Not the conflicted
  file's U, which came later and kept a whole copy of the file for every
  pick, with no bound: 500 picks in a 1.3 MB lockfile, 628 MB. Each pick now
  keeps the span it changed and the file's length and hash after it — 50 KB
  for the same 500, 1.2 ms to take and 0.8 ms to undo a pick — and at most
  1,000 picks are kept (2026-11-01). Rather than compressing whole copies:
  what a pick changed is all an undo needs.
- The heap's small stack-sized buffers are on the stack, not the heap; no
  preallocation found that a smaller need would not fill.
- Frames: **a frame drawn again with nothing changed makes no heap
  allocation** — a test, with a commit and its diff open, counts them. And
  a test opens everything a repository holds and closes it, three times, on
  `std.testing.allocator`, which fails on a byte left behind.

  Both were from before the author filter, the dialogs and the toasts
  (2026-11-01). Counted on those too, the filter was not true to it: with
  an author picked or a search typed, the history's rows shown were listed
  on the heap every frame — one allocation a frame. They go in the frame's
  arena now. A dialog: none. A toast: two over its first frames, dvui
  setting its window up, then none. The open-and-close test goes through
  the filter, a dialog and a toast too.

  The exit freed less than the tests did: the authors' index, a conflicted
  file's picks, the pull requests' cards and form, the pickers' filters.
  One `freeViews` now, called by both. A Debug run of a repository,
  closed: no leak reported, before as after — those fill only once their
  views are used.

## Idle, taken apart again (2026-10-29)

Nothing draws without a reason now, and every reason is an event:

- **Workers wake the window when they finish** — a command, a status or
  history read, a picture, a GitHub call (`run.wake`). Before, each kept the
  window drawing while it was out: a picture download, up to 10 s, was
  frames at the display's rate for 10 s; a running command too. And since
  the watcher, a status read it set off was drawn only at the next frame
  something else asked for — a mouse move, or the 30 s net. One wake per
  frame however many threads ask (`wakeUi`, an atomic flag).
- **No continuous animation.** dvui's spinner turned every frame and the
  loading screen breathed every frame: both step on a timer now, five and
  twelve times a second. dvui's own motion is off (`reduce_motion`, no
  0.12 s hover fade), so a button under the mouse is one frame, not eight.
- **No vsync.** Zit draws on a change, not every refresh of the display:
  waiting for the next one only added up to 16 ms between a key and its
  effect.
- **Settings are written once things are quiet** — 400 ms after the last
  change, instead of at every one (a column dragged was a write a frame) —
  and a write that fails is tried again 0.4, 0.8, 1.6 s… later, up to a
  minute. At exit, at once.
- A test sweeps the mouse over the whole window, then counts the frames
  until it stops asking: fewer than five. dvui's `settle`, which every
  interface test goes through, already fails at 100 in a row.

Measured, lowest of runs: idle **0.07–0.10 %**, 0.7–0.9 wake-ups a second.
The first 30 s with an empty picture cache — pictures downloading, the
fetch, the pull requests — **2.5 %**, where the first measurements of this
file saw 17.8 and 49.5 % (on the real repository, with its fetch over the
network: not the same run, so not a strict comparison). The same window
measured 9.5 and 20 % in other runs: start-up on a live desktop is the
noisiest number here.

## Algorithms (2026-10-29)

Looked for, then measured on the shapes Zit meets: the repositories here have
30–150 refs, 1,700–4,600 commits, a handful of changes and up to ~1,000
files — and, for what a team's repository can have, one made with 3,000
branches.

| Frame, Zit's own code (`appFrame`, not the drawing) | Before | After |
|---|---|---|
| ~4,600-commit repository, sidebar open | 4.0 ms | — |
| 3,000 branches, sidebar open | 45 ms | **6.7 ms** |
| 3,000 branches, all hidden | 68 ms | **7.0 ms** |

- **The sidebar built every line of a section**, 3,000 for 3,000 branches,
  when a dozen show: folded, the same frame took 6.5 ms. It builds the
  lines on screen now, as the graph always has — every line is
  `style.side_row` high, so where each sits is arithmetic and two spacers
  stand for the rest (`sideRows`). A test scrolls a section of 60 to its
  end and finds the last branch built and the first not.
- **"Is it hidden?" was a walk through the hidden list**, asked for every
  ref drawn and every ref walked: 23 ms a frame with 3,000 hidden. A set now,
  beside the list (`hidden_set`), and the history read builds one for itself.
- The graph's layout is O(commits × lanes), lanes at most 64: 0.3 ms.
  `path:`/`code:` hits were a hash set already. Filtering 4,600 commits for
  a search, every frame while one is typed: 0.1–1.4 ms — under budget, not
  cached.
- The profile of the 4 ms frame (`eu-stack` on the test binary) has no
  hot spot: it is spread over the forty-odd lines drawn, text above all.
- One-byte needles: `std.mem.count` already turns them into the vectorised
  `countScalar`; no multi-byte search runs in a loop over anything large.
- **No SIMD:** nothing measured spends its time where it would help. The
  lexer is 7 ms over 50 whole diffs and runs only on the forty lines on
  screen.
- The fixed `mmap` threshold, measured where it could cost — the history
  read's arena, 50 diffs: 95–101 ms and 28–31 ms with it or without, the
  same within the noise.

The test backend draws in software: 51 ms of each of its frames is that,
not Zit, and is left out of the numbers above.

## Binary size (2026-11-01)

What the release builds weigh, ReleaseSafe and stripped, as `zig build
dist` makes them:

| | develop | After | |
|---|---|---|---|
| Linux x86_64 | 12,716,344 | 6,823,832 | −46 % |
| Linux aarch64 | 11,518,600 | 5,974,264 | −48 % |
| Windows x86_64 | 12,843,520 | 7,284,736 | −43 % |
| Linux x86_64 archive | 5.5 MB (0.1.2) | 3.2 MB | |

Where it went, from the symbols of an unstripped Linux build grouped by
origin: SDL 3.1 MB (27 %) — its dynamic API linked every function, the
software blitters, audio, joysticks and HID, cameras — then Zit 1.5 MB
(`appFrame` alone 194 KB), std 1.3 MB, dvui 1.1 MB (its debug window
0.6 MB), libgit2 and zlib 1.1 MB, fonts 0.9 MB (the ten Bitstream Vera faces
of dvui's Adwaita theme 578 KB of it), FreeType 0.8 MB, mbedtls 0.7 MB.

Each change measured alone against develop, Linux / Windows, in bytes:

| Change | Linux | Windows |
|---|---|---|
| C libraries: a section per function, so the linker drops each unused one | −1,450,480 | −861,184 |
| SDL, FreeType, mbedtls built ReleaseSmall | −2,000,624 | −1,597,440 |
| SDL: video and events only, no dynamic API | −1,061,984 | −921,088 |
| dvui: no tree-sitter, no tinyfiledialogs | −230,384 | −1,779,200 with FreeType out too |
| dvui: no debug window | −664,160 | −623,616 |
| dvui: Adwaita's fonts | −513,376 | −513,536 |
| No unwind tables (`-Dtrace` keeps them) | −788,928 | — |
| Icon: its 256 px image as a PNG | — | −259,584 |
| Unstable sorts where the order is total | −50,112 | −47,616 |
| Loops for ten `inline for`s | −6,544 | −8,704 |

The dvui and SDL changes have no option to ask for: the build edits a
copy of dvui's sources and SDL's config header, finding each place by the
text around it, and fails saying where when a new version has moved it.

Tried and not kept:

- **stb_truetype for FreeType**, a dvui option: −845,552 on Linux, but
  side by side on Windows its text is wider and softer — a line of the
  history shows three fewer letters. FreeType built for size draws the same
  pixels as before (0 of 67,580 differ).
- **LTO:** −534,080 alone, but +366,160 on top of the rest, and the
  Windows build no longer links (`wmemcpy`, `isnan`).
- **dvui's Zig code ReleaseSmall** too: −2.3 MB, but its safety checks gone
  in code that runs every frame.
- **No `.pdata` on Windows** (−397,312): x64 code there is unwound through
  it, and the system's exception dispatch walks through Zit's frames.
- **HIDAPI alone off:** SDL's build breaks; joysticks have to go with it.
- `inline for`s in Zit were not where duplication weighs: dvui's nineteen
  slider copies (gone with its debug window), std.json's typed parsing
  (72 instances), dvui's `log.err`s.

## Lists built whole (2026-11-01)

Three lists still built a widget for every row, every frame, the menu
open or the commit picked: a commit's files (capped at 2,000 rows for it),
two commits compared (no cap) and the authors' menu, where each row also
asked for its picture. They build the rows in sight now: `rowsInSight`
reads where the list's box sits against the clip — the scroll area it is in,
however deep — so a list in the middle of the commit pane, whose own scroll
it is not, does it too; spacers stand for the rest, as in `sideRows`.

`appFrame` alone, median of 30 frames in the test backend, Windows
(i7-1185G7):

| | Before | After |
|---|---|---|
| A commit of 2,000 files picked | 20.4 ms | 2.1 ms |
| The authors' menu open, 300 authors | 12.3 ms | 4.3 ms |

Two commits compared go through the same rows and `rowsInSight`, and were
not timed apart. The 2,000-row cap is gone: a commit of 20,000 files lists
them all at the same cost.

## Quadratic, measured (2026-11-01)

An audit of the code merged since 0.1.2 named four loops inside loops.
Measured on Windows (i7-1185G7) before changing any:

| What | Before | After |
|---|---|---|
| A frame with 5,000 changes, all picked (`appFrame`) | 62.4 ms | 2.9 ms — none picked: 3.0 |
| `parseConflicts`, 500 regions in 1.3 MB | 87.9 ms | 0.6 ms |
| Resolving its 250 safe regions at once | 270 ms | 1.0 ms |
| A frame, 5,000 commits, the oldest picked | 5.0 ms | not changed |
| A frame, 5,000 commits, 3,000 branches against none | +1.5 ms | not changed |

- **Picked changes** were a list, asked "is this one picked?" for every
  row drawn and, counting them for the "Stage 5" link, for every change of
  the list: 5,000 × 5,000 path comparisons a frame. A set beside the list
  now, as `hidden_set` is beside the hidden refs.
- **A conflict region's base** was looked for from the region to the end of
  the file — to the end each time with git's default markers, which have
  none. Up to the region's split now.
- **"Resolve the safe ones"** replaced one region at a time, a copy of the
  whole file for each. One pass now (`git.replaceRegions`).
- **`History.indexOf`** goes through the history, asked a few times a
  frame for the commit picked: nothing to measure at 5,000 commits. Left.
- **The refs drawn on each line** are looked up through all of them: 1.5 ms
  a frame at 3,000 branches, over a 4.3 ms frame — only while something
  moves, since nothing draws at rest. A table of refs by commit would have
  to be kept in step with every history read; left, as the search's
  filtering was.

## The checklist, line by line (2026-11-28)

A general optimisation checklist gone through against this file and the
code: where each line stands. *Done* points at its section above.

| Line | Where it stands |
|---|---|
| Measure, never suppose; RSS in `status`, ticks in `stat`, Private_Dirty | Done — *Method*, `scripts/measure.sh` |
| Written ceilings, checked before a delivery | Done — *Ceilings* |
| Write down what failed, with numbers | Done — *Tried and not kept*, *Wrong, measured* |
| A bench command comparing two variants | Done — `zig build bench -- --save/--vs` |
| Release builds without safety checks tested | Done — *Method* step 4 |
| ReleaseFast/Small per dependency | Done — SDL, FreeType, mbedtls ReleaseSmall; Zit ReleaseSafe on purpose |
| Strip, no unwind tables, `-Dtrace` | Done — *Binary size* |
| Cut dependencies' options | Done — FreeType kept on measure (stb_truetype drew worse) |
| Only the resources used | Done — Adwaita's fonts out |
| Unstable sorts where the order is total | Done |
| Fewer generics / `inline for` | Done — measured, little there |
| Measure each "smaller" idea | Done — LTO grew the binary |
| Size by symbol | Done — *Binary size* |
| Graphics backend measured first | Done — GPU, Vulkan, OpenGL; D3D12 on Windows |
| Big temporaries through the OS | Done — fixed `mmap` threshold |
| Compact long-lived arenas | Done — the history's arena |
| Per-thread cost | Done — TLS, Windows stacks |
| Not in RAM what can live on disk | Done — undo is the reflog |
| Grow big buffers without leaving old ones | Done — lists grow on the heap, copied once |
| Compress what is rarely read | Not needed — a pick's undo keeps the span it changed |
| Bound what grows with use | Done — output, history, requests, diffs, picks |
| Give the frame arena back past a threshold | Measured, not needed: 14 KB a frame, 480 KB for the LIFO one, in the views used most; dvui keeps 90 % of that |
| Free buffers unused for N frames | As above |
| Allocate to the real need (decompression) | Not applicable — no decompression in Zit; curl's, pictures capped at 1 MB |
| No allocation per frame at rest, counted | Done — a test |
| Leaks in tests, open and close all several times | Done — a test |
| Know the floor | Done — 16 MB dirty with no repository |
| Event-driven loop | Done — *Idle, taken apart again* |
| No continuous animation, no vsync | Done |
| A test failing on frames in a loop | Done — the sweep test, and `settle` fails at 100 |
| One wake-up a frame from other threads | Done — `wakeUi` |
| Writes delayed, backed off | Done — 400 ms, then 0.4 → 60 s |
| Only what is visible built | Done — graph, sidebar, diffs, lists |
| Cache what changes with its inputs | Done where it paid |
| Don't restart from the document's start | Done — the lexer runs on lines shown |
| Only the active element | Done |
| Compare in place | Done — `sameDiff` |
| An index once a frame | Done — the sets |
| Don't cache what costs µs | Done — the search, the refs by commit |
| Hunt O(n²) | Done — *Quadratic, measured* |
| Vectorised std primitives | Done |
| SIMD after a benchmark | Measured, not needed |
| Allocator change on the hot path, measured | Done — the `mmap` threshold |

Still open, from before: the author pictures of a new repository spread
over its first minute. (The bounded topological order is done: see *Bench,
2026-10-29: git/git*.)

Tried, not kept (2026-11-28): a 250 ms pause before each picture's lookup,
on the fetching thread. Not measured: on git/git with an empty cache, one
run fetched 102 pictures over 40 s (12.2 % CPU, Zit alone — curl's own is
not counted), the next ones none at all, with the pause and without — the
lookups stop for the session at their first failure, and the hosts had
started refusing after the first runs. Measure it on a network that answers,
alternating builds, before trying again.

**The features of 2026-11-28** (sidebar fill and icons, group drag, line
picks across hunks, conflict line picks, multi-branch rebase, review
comments, focus mode, SSH keys) measured on the 23-commit demo repository,
`scripts/measure.sh`, 20 s idle, alternated with the build before them:
lowest runs 0.05 % idle CPU and 0.8 wake-ups a second both, RSS 30–34 MB,
Private_Dirty 16–18 MB. Single runs of either build read 4–14 % while the
desktop was in use — the "a mouse crossing it only ever adds" of *Method*.
A temporary test hovered every 40 px of the window, sections folded, one
open, all open, and found no spot where frames go on. Binary: 7,574,376 →
7,679,592 bytes (+1.4 %).

## Wrong, measured

- **"Zit burns 20–50 % CPU when idle."** 17.8 % then 49.5 % in the first two
  runs — measured 8 and 15 s after start, on the real repository: the
  background fetch, GitHub calls, and the author pictures still arriving. Settled,
  on a copy: 1.0 %.
- **"The main thread renders all the time."** Sampled: 149 of 150 stacks in
  `ppoll`, inside `SDL_WaitEventTimeout`. dvui's refresh log: about five
  frames a second, started by the status poll landing or a picture arriving,
  and a second one each time for the widgets whose size moved.
- **"The lexer is what makes a diff slow."** The first lexer case took 63 ms
  for 50 commits; 57 of them were libgit2 reading the diffs. The lexer
  alone: 7 ms.

## Measured before (ARCHITECTURE.md's numbers)

Not to be tried again without a reason the numbers did not have:

- Renderer on Linux: OpenGL 117 MB RSS, Vulkan 58 MB, SDL's GPU renderer
  49 MB, same CPU — GPU first, then Vulkan, then OpenGL.
- libdecor on Wayland: its GTK plugin is 24 MB of RSS for a title bar; off
  except under GNOME (and the window draws its own frame now anyway).
- One malloc arena instead of one per thread: 6 MB the history thread's
  arena kept pinned.
- `malloc_trim` after every snapshot swapped out: the heap does not keep
  each refresh's high-water mark.
