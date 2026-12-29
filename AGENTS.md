# Crane: the rules for agents

Crane is a general-purpose browser engine in Zig, on V8: everything a headless browser runs. **The goal is the best web
engine, not compatibility with any one framework**: a framework's suite verifies, it never scopes.

These are the rules for every change. Each stands in full, with its date and reason, in
[docs/agents/the-rules.md](docs/agents/the-rules.md); what belongs to one part of the tree is in that part's file (last table),
read before the first change there. "The user" marks his own words. What a program checks is one line here.

## What decides

1. **The specification first.** Load the whole algorithm from `specs/`, never fragments; implement it step by step, with numbered
   comments. A missing or six-month-old one is fetched first, as its own commit.
2. **The best solution, never a vote** (the user: "stop following the browser majority. I want you to select the best solution"),
   even against the spec. See how Chrome, Firefox and Safari do it (rule 6), and the research. A departure: a comment at the code, a row in
   docs/deviations.md, a ruling of the integrator ("main").
3. **Crane is a browser of its own** (the user: "do fair comparisons and contrasts between ALL the ... major browsers"): what names
   one of the three names all three, each with its version and what it does, or "not asked".
4. **What works stays**: nothing is removed because others lack it. No passing web test is given up without the user's word.
5. **No invented paths**: every behaviour reaches the engine as in a browser, for hosts and tests too (the user: "We should never
   special case something").
6. **Other engines' code** (the user: "you can reproduce this in Crane, just not directly copy/paste the original code"; never
   opened, "only if the licence is prohibtive"): a file whose own header is LGPL, MPL, GPL, AGPL or no licence is never opened: ask
   that browser from outside. A BSD, MIT or Apache-2.0 file may be followed or copied: file and licence cited, its notice in the same
   change. A hand-in lists the foreign files read.
7. **V8 is stock** (the user: "WE ARE USING THE STOCK v8"): never patched, no patch proposed.
8. **Correct before fast.** Speed is counted in instructions; a change says what it costs. A row more than 3 % over main, in
   instructions or in the memory that Crane holds, is cleared only as docs/performance.md says.
9. Where there is no specification (handles, lifetimes, teardown, the build): read the code and measure. A cause is shown, not argued.

## A change

1. **An issue before the work**, searched for first; one issue is one thing that a landing can close.
2. **The failing test first**, a commit of its own ("red:"); a leak has its count.
3. **The cause, not the symptom**: no workaround, no retry, no longer limit. A test that fails now and then is a bug.
4. **Commit each logical unit.** `zig fmt src/ tests/ tools/` before it.
5. **Hand in as soon as it is proven**, main merged in: `~/crane-bin/lander prove --red=<commit> --message=<file>`, one background
   command: lints, `crane-check`, the test directories you reach, your new tests ten times. Then one line to main. Say which web tests,
   cost pair and macOS runs you made. The message says what was wrong, what a page or a client sees now, `Fixes #N` and a
   release note.
6. Whole runs (all tests on both systems, the whole web comparison, the cost pair, the release and its smoke) are the landing's.
   A change to V8 handles also owes the regression protocol (tests/AGENTS.md).
7. What your change needs and `src/` lacks is mocked with a clear `TODO`, never skipped in silence.

## Tests

- Count events and instructions, never time; a clock is only the limit at which a test gives up. Wait for a condition.
- `std.testing.allocator` always. A test assumes only what the process start makes, and leaves the process as it found it.
- Upstream tests in `tests/wpt/` are never edited; Crane's own are in `tests/wpt/crane/`.

## Boundaries (a lint refuses what breaks them)

- **An impl is reached only through its own generated interface.** In an impl `get_`, `set_`, `call_` mean "exposed to script" and
  nothing else. An unimplemented member is never exposed.
- **V8 only in `src/runtime/engines/v8/`** and `tests/v8/`; all else calls the `engine` protocol. **The OS only in `src/platform/`**,
  behind the `platform` protocol. **build.zig names no engine, system or library.**
- **No new `threadlocal`, no container-level `var`**: state has an owner.
- **Generated files are never edited**: change the generator or the IDL, `zig build codegen -- --dest-root src/webidl/`.
- **Tools are Zig.** Baselines in `tools/` only go down, by `-- --update`, never by hand.

## Memory

- `defer` at the allocation, `errdefer` on error paths. Every `v8_*` call that returns a pointer allocates: the caller owns it.
- What keeps a node for script holds it through `src/dom/node_holds.zig` or a traced edge, never a bare pointer.
- Before you free what script or another thread can reach, prove that nobody holds it: the default is "not safe".
- No leak, in Zig or C++. No `std.debug.print` in a hot path.

## Working here

- **Lane agents compile nothing on this Mac**: every build, test and benchmark goes through `tmp/remote/crane-remote.sh` or
  `crane-pool.sh`, one background command each, never polled. Always `-j2` or what the script gives, never a bare `zig build`. Builds
  have no debug information; build again with it to look at a failure. Zig is 0.17.1, pinned.
- What is not source or a committed doc goes to `tmp/`, and is **deleted as soon as it stops being useful**: worktrees, caches,
  servers, folders on the hosts. End only processes whose number you know to be yours.
- **Only the integrator writes to GitHub.** Public text names no host, path, lane, ruling or competing browser, and never how an open
  crash or hang is reached.
- **Milestones are for features, bugs are in the backlog** (the user); what is critical goes first: a crash or an end of the
  browser that a page or a client can cause, lost data, a security hole, whatever got worse since the last release.
- **Times are US Eastern, 12-hour, and say so**: `4:52 PM ET`, read from the clock.
- **Record what you learn** if it can recur and no program can stop it: `docs/lessons/`, one line in its index. Stuck on a symptom,
  grep there first.

## Before you work in X, read Y

A comment that cites `AGENTS.md "<heading>"` means that heading in one of these, or in the-rules.md.

| X | Y |
|---|---|
| `src/` | [src/AGENTS.md](src/AGENTS.md) |
| `src/webidl/`, an impl, codegen | [src/webidl/AGENTS.md](src/webidl/AGENTS.md) |
| V8, `src/runtime/` | [src/runtime/AGENTS.md](src/runtime/AGENTS.md) |
| pictures, the renderer | [src/picture/AGENTS.md](src/picture/AGENTS.md) |
| `src/platform/`, the OS | [src/platform/AGENTS.md](src/platform/AGENTS.md) |
| a test, the launcher | [tests/AGENTS.md](tests/AGENTS.md) |
| a tool, a lint | [tools/AGENTS.md](tools/AGENTS.md) |
| `specs/` | [specs/AGENTS.md](specs/AGENTS.md) |
| web tests, the runner | [.claude/rules/wpt-workflow.md](.claude/rules/wpt-workflow.md) |
| `build.zig`, the toolchain | [.claude/rules/build-and-toolchain.md](.claude/rules/build-and-toolchain.md) |
| a lesson | [docs/lessons/AGENTS.md](docs/lessons/AGENTS.md) |
| speed, memory | [docs/performance.md](docs/performance.md) |
| an issue | [docs/agents/github-issues.md](docs/agents/github-issues.md) |
| a landing, a gate | [docs/agents/working-on-crane.md](docs/agents/working-on-crane.md) |
| a release (only on the user's word) | [docs/releasing.md](docs/releasing.md) |
