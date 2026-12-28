<!-- Keep this file under 200 lines: rules here, details in the files the index names. -->
# Agent Guidelines for Crane

## What Crane is

**The goal is the best web engine, not compatibility with any one framework.**
Crane is a general-purpose browser engine: the target is everything a headless
browser engine can run, with rendering and layout the single deliberate
exclusion. A framework's test suite - React's, or anything else's - is a way to
VERIFY that, never a way to scope it.

- "Framework X does not use this" is never a reason to leave something out, nor to stop halfway through an algorithm: the spec is the starting point and WPT measures the gap.
- Where the spec, or the browsers, could go more than one way, golden rule 2 decides: the best solution for Crane, never a vote.
- **Stuck on HOW to implement something?** Read how Blink, Gecko and WebKit each did it (V8 for the engine) BEFORE designing, and choose what fits Crane's architecture, citing all three and why; never one engine by default. Also search the academic research (the user, 2026-12-17): a published approach no vendor ships may be the best one for Crane. Take the design, never the code.
- **Other engines' code: what the license allows** (the user, 2026-11-15): reading their source and reproducing a browser's algorithm in Crane's own code is fine ("you can reproduce this in Crane, just not directly copy/paste the original code"; cite the file and function); copying or translating is allowed ONLY where the exact upstream FILE's license allows it in MIT-licensed Crane ("unless the project's license allows for it ... if it is the preferred path"): BSD, MIT or Apache-2.0, the source cited ("in those cases we should cite the source"); never LGPL, MPL or GPL; unclear counts as copyleft (ask "main"). For BEHAVIOUR, check all three browsers (docs/agents/working-on-crane.md).
- **No invented paths** (the user, 2026-11-04): every behaviour reaches the engine through the paths a browser has. That holds for hosts and crane too: crane IS the headless browser, so it reaches pages only through a browser's algorithms (browser-UI navigation, traversal, window.open, CDP), never a host-only shortcut. A host-only path is a defect to remove, not a place to patch; a fix that keeps a copy in sync instead of reading the spec's source is not a fix.

**Not everything has a spec.** V8 handle ownership, allocator lifetimes and
teardown order are engine concerns — read the code, not `specs/`.

## Golden rules

1. **The spec is the starting point.** Implement spec algorithms step by
   step, with numbered comments, unless rule 2 chooses otherwise.
2. **Choose the best solution - never a vote** (the user, 2026-12-16 12:33
   AM ET: "stop following the browser majority. I want you to select the
   best solution"; asked whether that includes departing from the spec:
   "B"). Where the spec leaves a choice, where Chrome, Firefox and Safari
   differ, or where the spec or every browser is worse than another way:
   read the spec and all three browsers (and any better idea), then choose
   the best solution for Crane on its merits - correctness, what real pages
   and agents need, security, performance, simplicity. A browser majority is
   evidence, not the decision. Every departure from the spec is recorded:
   a comment at the code citing the spec step, what each browser does and
   why Crane's choice is better, and a line in docs/deviations.md with the
   WPT subtests it changes. The integrator rules on each one.
   **Crane is a browser of its own, not a Chrome-like one** (the user,
   2026-12-26: "do fair comparisons and contrasts between ALL the ... major
   browsers"): whatever names one of the three - a table, an issue, a
   question, a ruling, a report, a release note - names Chrome, Firefox and
   Safari, each with what it does or "not asked", and the reason stands
   without "as in Chrome". What works in Crane is never taken away because
   other browsers lack it. (Rule 2 until
   2026-12-16, browsers-decide with the majority as tie-break, is kept as
   history in docs/agents/working-on-crane.md.)
3. **Performance matters**, but correctness comes first. Never sacrifice
   correctness for speed.
4. **Commit after every logical unit of work.** A feature, a fix, a passing
   test, a refactor — commit it. Do not accumulate changes.
5. **Handle dependencies correctly.** Check `src/` for the real implementation.
   If it doesn't exist, mock it with a clear `TODO` marker — never skip it.
   That covers internal dependencies, never a member exposed to script: an unimplemented member is never exposed (src/webidl/AGENTS.md, "Names are the binding map").

## Doing a task

All tasks: failing test first, commit each logical unit, `tmp/` for scratch.

Then branch on type:

| Type | First move |
|------|-----------|
| **Spec** | Load the full algorithm from `specs/` |
| **Bug** | Reproduce with a test before touching code |
| **WPT** | Isolate one test, fix, uncomment all, re-verify |
| **Engine** | Measure before and after; regression-check with timers |

- **Spec work:** load the complete algorithm section from `specs/` before writing, never grep fragments; a spec not in `specs/` is fetched (`specs/get`) as its own commit, and one cached six months or more is compared with upstream first; `specs/idl/` is a pinned webref snapshot, updated only by the procedure in specs/idl/WEBREF.md (specs/AGENTS.md).
- **Engine work** (handle ownership, allocator lifetimes, teardown order, the FFI, build/codegen): there is no spec - read the code, and prefer a measurement (`gc_bench`, `leaks --atExit`, the live-handle counters) over an assumption.
- **The 3% memory bar reads what Crane holds** (the user, 2026-11-15, 11-17, 11-23, 11-25): memory rows are judged on steady + peak (never the end mark) on a memory-only pass with `MallocLargeCache=0` and `MallocMaxMagazines=1` on both sides; time and instructions stay on the default pass. A row over 3% may be cleared only by rule (a) common levels, (b) the collected figure, or (b) mode against mode, with every launch printed; `perf_bench cost` applies them (the full rule: docs/performance.md "A lane's cost pair").
- **Batch the expensive gates** (the user, 2026-11-01): each change still gets its own cheap red/green proof; changes whose files and WPT directories do not overlap share one native gate, one runner build and one A/B; before starting any gate or run over 20 minutes, batch in what else is about to land; merge current main into your branch before you report (docs/agents/working-on-crane.md).
- **Handle-ownership changes:** `zig build test` and the DOM WPT files are not sufficient - run the regression protocol (timers x3), and call a sweep-only crash fixed only when same-list counts say so (tests/AGENTS.md).
- Everything you generate that is not source or a committed doc goes in `tmp/`; background jobs use `$CLAUDE_JOB_DIR/tmp`; the project root holds committed docs only.
- **Times are US Eastern, 12-hour, and say so** (the user, 2026-11-14): every time written for a person (messages, reports, window lines, held-files.md, briefs, commits, docs) reads like `4:52 PM ET`, never 24-hour or UTC, stamped from the clock with `TZ=America/New_York date '+%-I:%M %p ET'`. Machine-read timestamps keep their format.

## Tests come first, in short

- Write the failing test first, then satisfy it; where that is awkward, adapt its form: a WPT failure's isolated test, a leak's count recorded before the fix, a test pinning a comptime predicate's default (tests/AGENTS.md).
- Unit tests use `std.testing.allocator` always, with realistic inputs and spec edge cases; it does not see C++ allocations, so measure those with `zig build gc-bench` and name leaks with `leaks --atExit`.
- A test directory is one executable, run by `tools/test_launcher` in seeded, shuffled batches: a test may assume only what the process start makes, and leaves the process as it found it; a race test between Browsers gives each Browser its own leak-checking `DebugAllocator`.

## Before every commit

```bash
zig fmt src/ tests/ tools/
zig build wpt-runner -j2 --cache-dir ~/Library/Caches/crane-z16-cache   # the one artifact WPT needs
zig build test       -j2 --cache-dir ~/Library/Caches/crane-z16-cache   # includes lint-impls
```

- `zig build test` also runs `crane-check` and `zig build lints`: every `lint-*` (a ratchet's baseline only goes down, tools/AGENTS.md), `codegen-check`, `check-src-tests` and `check-impls-boundary`, and no suite. Run `lints` alone first: minutes.
- **The release crane runs before every merge** (the user, 2026-11-24 7:01 AM ET: "do it"; 2026-12-16, the console retired: "confirm the build with the crane bin"): the branch's release crane, built as published (`zig build crane-release crane-smoke -j2 -Dcpu=apple_m1`; a native-CPU build missed the 2026-11-23 break), runs `crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'` and prints exactly `<html><head></head><body>42</body></html>`, and `crane-smoke` says PASS (a function called with arguments over the DevTools port and over MCP, #1394), on the tree that merges, whatever exemption the lane claims; the merge report quotes the line. A pool Mac's stored crane of exactly that tree may run it instead (.claude/rules/build-and-toolchain.md). Debug tests and the WPT runner cannot see a release-only break.
- **Verify mode:** a branch that adds or changes tests also passes `zig build test-verify` and `wpt_runner --repeat=10 --verify`, and its merge report quotes both (tests/AGENTS.md, "Verify mode"). test-verify runs plain on both OSes, and with `-Dsanitize-thread` on Linux, and on macOS as well only when the diff touches macOS-specific code (the user, 2026-12-14 2:23 PM ET: "4 yes"; `merge_gate --verify-plan --tip=<sha>` says which).
- **The merge train** (the user, 2026-12-14 2:23 PM ET: "1 yes"; widened 2026-12-21 9:58 AM ET: "share the comparisons"): when two to twelve lanes are ready together, the integrator runs every native gate and verify on both OSes, the release smoke and the FULL A/B (bug-finding run, timers x3, WPT verify) once, on their combined merge tree. That tree is the tree that merges, so the evidence counts for every member. WIDE members may train together. Each A/B finding goes to the one member whose WPT area reaches it, or else to the members whose own trees reproduce it in a targeted re-run. Each lane's cost pair stays its own, because a cost row must be attributable to one lane's diff (docs/agents/working-on-crane.md, "The merge train").

All three must pass. For changes to V8 handle ownership, they are not
sufficient — see the regression protocol above.

## Building

- **Never run a bare `zig build`, and always pass `-j2`:** every artifact that embeds the tree compiles all of it, a Debug one in 3 to 5 GB and a release in 20 to 56; on a shared machine run `./zig-out/bin/wpt_runner` directly (.claude/rules/build-and-toolchain.md).
- **Lane agents compile nothing on this Mac** (the user, 2026-10-29): every `zig build`, test run and benchmark goes through `crane-remote.sh` or `crane-pool.sh`, a lane's tests to x86-64 Linux where it has room, else to arm64 Linux or a Mac (`crane-remote.sh` decides), what has debug information to x86-64 Linux only (.claude/rules/build-and-toolchain.md); on the Mac a lane edits, reads, runs git and `zig fmt`.
- **Local builds use `--cache-dir ~/Library/Caches/crane-z16-cache`, never a cache in `/tmp`;** `zig build codegen` and `codegen-check` use a cache of your own (`~/Library/Caches/crane-<lane>-codegen`, deleted when you are done).
- **The toolchain is Zig 0.17, pinned** (the user, 2026-10-28 and 2026-12-24): `0.17.1` as published, enforced by `build.zig` (`tools/zig_toolchain.zig`); the global cache only through `ZIG_GLOBAL_CACHE_DIR`; configure-time reads are tracked inputs, never `b.graph.poisonCache()` (`zig build check-configure-cache`); never an `xcrun` shim on PATH (.claude/rules/build-and-toolchain.md).
- **The production WPT runner is the release crane's build** (the user, 2026-11-09; about 12 minutes cold); the bug-finding runner is ReleaseSafe with Crane's modules in Debug; an A/B compares runners built in the same mode as its baseline (.claude/rules/wpt-workflow.md "The runner's build modes").

## Boundaries

- **Impls:** an interface's impl is reached ONLY through that interface's own generated file - no other impl, not an ancestor's, and no other code names an `XImpl` or imports `impls`; the build enforces it (only the generated layer imports `impls`, each impl is a module of its own: `zig build check-impls-boundary`); a step with no IDL member goes through a `src/dom` hook its owner installs; shared helpers live outside `src/webidl/impls/`; never cast another type's `_internal` to its `InternalState` (src/webidl/AGENTS.md, "The impls boundary").
- **Names are the binding map:** in an impl, `get_`/`set_`/`call_` mean "exposed to script" and nothing else, and a mixin's member is implemented once, in the mixin's impl; a private function never takes one of those prefixes (src/webidl/AGENTS.md).
- **Never edit generated files** (`src/webidl/{interfaces,typedefs,dictionaries,callbacks,mixins,namespaces,enums}/`, the directories `codegen-check` compares): fix the codegen or the IDL and regenerate with `zig build codegen -- --dest-root src/webidl/`, one invocation over both sources (src/webidl/AGENTS.md, "WebIDL codegen").
- **V8 is stock** (the user, 2026-12-27: "WE ARE USING THE STOCK v8"): its sources and its build files are never patched, whatever a patch would repair, and none is proposed. A fault of V8's is answered in Crane's own design (a process for each page, #691), by a newer V8, or by a report to V8.
- **Engine:** V8 types and calls live only in `src/runtime/engines/v8/` and `tests/v8/`; everything else calls the `engine` protocol, and a new engine need is a new protocol operation, requested from the integrator; ownership is in the types - a `JSValue` parameter is borrowed, what the caller must release has an owning type (src/runtime/AGENTS.md, "The engine boundary").
- **Platform:** no new OS access outside `src/platform/` (files, clocks, network, threads, process, getenv, randomness, curl, sqlite, mbedtls); everything platform-specific goes through the `platform` protocol (src/platform/AGENTS.md).
- **Build:** build.zig names no engine, operating system or platform library: those needs live in the adapters' `engine_build.zig` / `platform_build.zig` and the kit's `kit_build.zig`, behind their build protocols; `zig build lint-build` (part of `zig build test`) fails on any such name (docs/platform-protocol.md 10.0).
- **Global state:** no new `threadlocal` and no new container-level `var`; state has an owner - the process, a Browser, a Tab, an agent or a realm - and a hook is installed once, at process start; a reviewed exception carries its `// process-wide:` or `// per-thread:` line (src/AGENTS.md, "Global state").
- **DOM lifetime:** an object that keeps a node for script holds it through `src/dom/node_holds.zig` or a traced edge, never a bare pointer; collected trees are freed in slices from the event loop, never inside the collector; no direct `.parent_node =` write outside NodeBase's setter (src/AGENTS.md).
- **Memory:** `defer` at the allocation, `errdefer` on error paths; every `v8_*` call returning a pointer allocates and the caller owns it - prefer not acquiring it, and prove the callee does not retain it before disposing it; a "safe to dispose" gate is an allowlist whose default is the safe answer; `ArenaAllocator.free` is a no-op (src/AGENTS.md, "Memory").
- **Tools are Zig:** anything committed to `tools/` or run by `build.zig` is Zig, tested with `std.testing`; only the existing WPT tools are exempt (tools/AGENTS.md).
- **Known debt only goes down:** the baselines in `tools/` never rise, and a change that touches an impl reference or a direct V8 call converts it; a baseline is never edited by hand, and the impls baseline reaches zero before Crane 0.1 (tools/AGENTS.md).
- **Upstream WPT:** never edit a test in `tests/wpt/` outside `crane/` to make it pass; Crane's own tests live in `tests/wpt/crane/`.

## GitHub issues

GitHub issues are the to-do list for this repository's code. The `github-issues` skill says how to call GitHub (its `gh api` forms: no GitHub MCP server is connected here), this section what an issue of Crane's is, and [docs/agents/github-issues.md](docs/agents/github-issues.md) has the body forms, the commands and the reasons. Only the integrator writes to GitHub; a lane hands main the text.

- **An issue before the work** (the user, 2026-12-15): every bug, finding and queued piece of work has its issue before anyone starts on it, searched for first, open and closed. One issue is one thing that a merge can close.
- **Its metadata is complete in the call that makes it:** the type (Bug: a wrong answer, a crash, a leak, a flaky test; Feature: a new capability; Task: speed, refactoring, tooling, docs), the finer kind as a label (`crash`, `leak`, `flake`, `conformance`, `perf`, `refactor`, `tooling`, `docs`), an area label (`tooling` and `docs` need none), `os:*` only where the problem or its fix is that system's, the Priority field and the milestone.
- **Milestones are for features, bugs are in the backlog** (the user, 2026-12-27): a milestone has three to five goals, each a parent issue, their pieces, and what is critical; every other issue has no milestone, and that is the backlog. Critical - a crash or an end of the browser that a page or a client can cause, lost data, a security hole, whatever got worse since the last release - is repaired at once, in the current milestone. An issue gets the milestone of the version that it ships in when it is fixed. Always an open milestone; an `upstream` issue has none.
- **The backlog has its share:** three lanes of ten work on it at all times, Urgent and High first, whatever the features need. A release goes out every four weeks with what is ready; a feature that is not stays behind its switch.
- **A bug is filed when somebody or something meets it:** a real page, a failing web test, a crash, a leak or a flake that was seen, a client or an agent, a slowdown that was measured, a security hole, a user. What was only read in the code is a line in the integrator's notes.
- **Priority decides what a lane takes next:** Urgent - a page or a client can crash the browser, make it read freed memory or lose data, or a flake stops merges; High - real pages, agents or a whole benchmark area get a wrong or a slow answer; Medium - the rest; Low - nobody has met it.
- **Title:** what is wrong or wanted, in plain words, at most 72 characters, with the figures left to the body and no `Perf:` or `Crash:` in front (the type and the label say it).
- **Body:** what happens, with the smallest page or command, and whether it was reproduced or only read in the code; what the specification says and what Chrome, Firefox and Safari do, with their versions; **Done when**, a list anyone can check.
- **It is public:** it names the problem, never a build host, a local path, a lane, a ruling or a competing browser (the user, 2026-12-21).
- **A large area is a parent issue**, and each piece that can land by itself is its sub-issue, so the parent shows how far it is. What has to land first is a `blocked by` link.
- **Status follows the work:** Backlog; In progress the moment a lane starts; closed by `Fixes #N` in the merge commit (`Refs #N` for a part of it). After a landing the integrator checks each one it named.
- **Every progress report gives opened against closed**, and how many of the closed came from the backlog.
- **Elsewhere:** what only our build machines run is tracked outside GitHub; a filing with another project gets a tracking issue here, label `upstream`; the public reports in Discussions, and the integrator opens the issue and links both.

## WPT and the 0.1 gate

- **The 0.1 gate: no file in the worklist blocks.** A file blocks when it times out, errors or crashes, or finishes OK with none of its subtests passing. The only exemptions are the user's six kinds - all-three-intentional, test-bug (filed upstream), `needs-renderer`, `needs-decoder`, `follows-majority` (Crane equals the browser majority subtest by subtest, or a recorded ruling) and `single-shipper` - each with its evidence in `tools/wpt_gate_exemptions.txt`; never self-ruled (definitions and dates: .claude/rules/wpt-workflow.md "The 0.1 gate").
- Fixing a file: isolate the one failing test, fix it, then uncomment everything and re-run the whole file; commit the fix and its test together (.claude/rules/wpt-workflow.md).
- Only main's runs go where the report reads them (`wpt-results/<label>/`, one directory deep), a lane's to `wpt-results/lanes/<label>/`.
- After a feature commit, regenerate (`zig build wpt-progress`; push `gh-pages` with main) and keep `docs/roadmap.toml` current; once per working session, a full worklist sweep at HEAD from a frozen runner, with its `journal.wptreport.jsonl`.
- Every summary reports the headline - blocking files and passing subtests, the rate outside `encoding/` and the mean per-file rate - beside the engine-boundary baseline total and the global-state total with its `by rule:` line.
- **WPT runs Crane only in its production configuration** (the user, 2026-11-09: "We should never special case something"): two builds of one tree. The PRODUCTION run (`wpt_runner`, the release crane's build and platform graph exactly) alone feeds generations, the site, A/B pass counts and timings. The BUG-FINDING run (`wpt_runner_bug_finding`: detection only) is never published or timed; its gate is no crash, poison read, leak or assertion, and any subtest that differs between the two runs is a bug listed with an owner in `tools/wpt_build_differences.txt`, which only goes down (.claude/rules/wpt-workflow.md "The two runs").

## Clean up as you go, not at the end

Delete each temporary artifact **as soon as it stops being useful**, not when
the task finishes. "I'll tidy up at the end" means it is still there at the end,
because the end is where context runs out and sessions get interrupted.

- Before reporting a task complete, verify rather than claim: `git worktree list`, `pgrep -fl 'gc_bench|wpt_runner|zig build'`, `du -sh /tmp/* 2>/dev/null | sort -h | tail -5`; kill the servers and background jobs you started in the step that stops needing them (docs/agents/working-on-crane.md).

## Non-negotiable

- Memory leaks, Zig or C++
- Committing a hand-edited generated file
- Referencing an impl from anywhere but its own generated interface - ancestors
  included; the compiler rejects it (`zig build check-impls-boundary`) and `zig
  build lint-impls`, with no baseline, names it (both part of `zig build test`)
- V8 outside the V8 adapter in **new** code - `zig build lint-engine` (part of
  `zig build test`) enforces it; see "The engine boundary"
- An engine, operating-system or platform-library name in build.zig - `zig build lint-build` (part of `zig build test`) enforces it; see "Boundaries"
- A new `threadlocal` or container-level `var` - `zig build lint-global-state`
  (part of `zig build test`) enforces it; see "Global state"
- A `get_`/`set_`/`call_` name on a function the generated code does not bind -
  see "Names are the binding map"; `zig build lint-impls` enforces it
- A new tool written in anything but Zig (the existing WPT tools excepted) -
  see "Tools are Zig"
- Deviating from a spec algorithm without saying why
- Debug output in the hot path — `std.log.scoped`, never `std.debug.print`; no
  unguarded `fprintf` in `v8_wrapper.cpp`. A prototype-chain dump guarded only
  by `strcmp(name, "HTMLDivElement")` ran on every wrapped element and emitted
  500,000 stderr writes in one benchmark.
- Leaving temporary artifacts behind, or deferring cleanup to the end of a task
  — see "Clean up as you go"

## ⚠️ Record what you learn

- When you learn something that could recur - a bug pattern, a better approach to a common task, user feedback on method, a systemic issue, a new best practice - you **must** record it as a lesson: a file in `docs/lessons/` and one line in its index, committed with the work that taught it (the format: docs/lessons/AGENTS.md).

Keep this file a rulebook. When a lesson becomes a rule, write the rule in its
section above and keep the lesson as the reason. When a lesson is superseded,
update its file with a dated **Status** line rather than leaving advice that
contradicts current practice.

## Lessons index

The index - one line per lesson, its title and takeaway - is
[docs/lessons/README.md](docs/lessons/README.md). It is kept out of this file
because every agent re-reads this file on every call.

- Starting a batch, read the lessons your brief names before you design anything; stuck on a symptom, grep `docs/lessons/` before theorising.

## Index: before you work in X, read Y

Every section moved out of this file kept its heading there: a comment citing `AGENTS.md "<heading>"` means the file this table lists it under. The two `.claude/rules/` files load by themselves only in Claude Code, for their paths; Codex, and a Bash read, open them from here.

| Before you work in | Read | Its sections (headings, and the bold leads comments cite) |
|---|---|---|
| any file under `src/` | [src/AGENTS.md](src/AGENTS.md) | Global state; DOM lifetime: reference counting; Memory (Zig side; The C++ seam — where the bugs are) |
| `src/webidl/`, codegen, an impl, code that reaches another type | [src/webidl/AGENTS.md](src/webidl/AGENTS.md) | WebIDL codegen; Never edit generated files directly; New interfaces; Names are the binding map; The impls boundary |
| the JavaScript engine, `src/runtime/`, `tests/v8/` | [src/runtime/AGENTS.md](src/runtime/AGENTS.md) | The engine boundary (rules 1-8) |
| `src/platform/`, anything that touches the OS | [src/platform/AGENTS.md](src/platform/AGENTS.md) | The platform boundary |
| `tests/`, a test, the launcher | [tests/AGENTS.md](tests/AGENTS.md) | Tests come first (A test directory is one executable; Seeds; Shapes; Three variants; Two kinds: Memory, Comptime predicates); Regression protocol for handle-ownership changes; Verify mode |
| `tools/`, a lint, a baseline | [tools/AGENTS.md](tools/AGENTS.md) | Tools are Zig; lint-impls; lint-engine; The other lints; Known debt — do not add to it |
| a spec, `specs/` | [specs/AGENTS.md](specs/AGENTS.md) | Know what kind of work you're doing (Spec work; Specs are cached in `specs/`); WHATWG specifications |
| WPT: a failure, a run, the report, the runner | [.claude/rules/wpt-workflow.md](.claude/rules/wpt-workflow.md) | Fixing a WPT failure; Keep the progress report current (The 0.1 gate; Keep the roadmap current); The two runs: production and bug-finding; The runner's build modes |
| `build.zig`, caches, `-j`, the toolchain | [.claude/rules/build-and-toolchain.md](.claude/rules/build-and-toolchain.md) | `crane-check` and the merge check; Local builds use `--cache-dir`; Never run a bare `zig build`; The toolchain is Zig 0.17; The release crane runs before every merge |
| a lesson: using or writing one | [docs/lessons/AGENTS.md](docs/lessons/AGENTS.md) | Record what you learn: the format; Lessons index: using them |
| how to work here | [docs/agents/working-on-crane.md](docs/agents/working-on-crane.md) | What Crane is: the details (Stuck on HOW; Other engines' code: what the license allows); Engine work; Batch the expensive gates; Generated files go in `tmp/`; Clean up as you go: the details; When in doubt |
| a GitHub issue: filing, sorting, closing | [docs/agents/github-issues.md](docs/agents/github-issues.md) | Filing one; The body forms; Parents and blockers; From start to closed; Labels; Why these rules |
| a release, a version, a dependency pin | [docs/releasing.md](docs/releasing.md) | The release, step by step; Versions; Dependencies and their tags; Signing; Patch releases; Rolling back |
