# Rules for all of src/

Moved verbatim from AGENTS.md (2026-11-03). The core keeps each rule as one line and points here; Claude Code loads this file when it reads a file under src/.

## Global state

**Crane runs isolated instances (Browsers) and every worker on their own threads, so state has an
owner: the process, a Browser, a Tab, an agent or a realm** - never a thread, never "whoever got
here first". The model and the rules for new state are in [docs/instances.md](../docs/instances.md);
read it before adding state.

1. **No new `threadlocal` and no new container-level `var`** (function statics included). Put the
   state on the object that owns it, or reach it through the realm you run in.
2. **A hook is installed once, at process start**, from its owner's `installHooks()` - never lazily
   in `init`, never on first use, never by making a throwaway object.
3. **Checked by `zig build lint-global-state`** (part of `zig build test`;
   tools/lint_global_state.zig) as a HARD rule (lane gstate4, 2026-11-03): every container-level
   `var` and `threadlocal` in src/ (function statics included) and every C++ global and
   `thread_local` is one of three things, and anything else fails:
   - **a hook slot** - `var x: Hook(T) = .init(..)`, `Hook` from the hook module
     (`@import("dom").Hook`, `@import("process").Hook` or `.hook.Hook`, `@import("hook.zig").Hook`
     inside src/dom and src/process). Its type is the rule (frozen after the process start): it
     needs no marker and no inventory entry. Never `threadlocal`, never in src/webidl/impls/, never
     its `value`/`overrides` assigned or taken by address - write through `install()`,
     `installing()` or `overrideForTest()`;
   - **reviewed process state** - a container-level `var` or C++ global with a
     `// process-wide: <why>` line directly above it: state that genuinely is one per process.
     Say why it holds with many instances on many threads, and how writes from several threads
     are safe - atomic, lock or init-once (an id counter whose only property is uniqueness, a
     diagnostic count, V8's platform);
   - **reviewed per-thread state** - a `threadlocal` or C++ `thread_local` with a
     `// per-thread: <why>` line directly above it: state whose owner is the thread. Say what
     makes the thread the right scope - a call-stack extent (what runs on this thread's stack
     now), an engine's own thread-local. Rare: a threadlocal is never per instance or per tab.
   A marker on the wrong kind fails, and so does a broken hook slot. `tools/global_state_baseline.txt`
   is the INVENTORY - every variable with its class, which the Crane test runner's digest reads -
   not a debt list: a reviewed variable new to it fails until `-- --update` records it (the
   integrator reviews each at merge), and `-- --update` refuses unmarked and misplaced ones.
   `-- --rename '<old>' '<new>'` records a same-file rename with the same kind, declaration and
   count. Never edit the file by hand. Since lane hookfreeze2 (2026-11-03) no recorded key may stay
   unmarked: `recorded_debt_allowed` is false in the tool and a test pins it. Report the total and
   the tool's `by rule:` line beside the engine-boundary total.

## DOM lifetime: reference counting

**Crane's DOM is moving to reference counting** (WebKit's model; the user, 2026-10-09): one model
under V8 and JavaScriptCore. Design: docs/refcount-design.md; the user's decisions:
docs/refcount-decisions.md. An object that keeps a node for script holds it through
`src/dom/node_holds.zig`, a counted hold that its state's `traceHeldNodes` names to the collector,
never a bare pointer; a generation check is only a teardown net. A traced edge (`engine.traceChild`)
is for what is no node: to a node it makes a wrapper script never asked for and writes a property
each time, 4,500 instructions (GitHub #785). A holder that the node itself keeps - natively, or by
its own edge, which is a strong hold while the node has no wrapper - keeps the node by an edge
still: a counted hold back is a cycle. Those are an Attr, a control's ValidityState, a text track, a
canvas's 2D context, an element's style map and a media element's source children. The slot of such
an edge says so (`engine.TracedSlot.to_node`): Debug panics at one that does not, and `zig build
lint-traced-edges` counts the ones that do. Collected trees are freed in slices from the event loop
(`runtime.gc.DeferredTeardown`), or, small and with nothing to end, at the agent's safe point after the
collection (`Slice.freeTree` in src/dom/plain_teardown.zig), never inside the collector.

- **An object stays while an event may still come that a listener of it hears**, whatever script holds of
  it: each standard says it of its own kinds. docs/kept-objects.md has the rule for each, where Crane
  holds it and which test collects in between; a new kind that fires events takes its row there, the
  keep and a line in tests/html/bst598_forgotten_objects_test.zig (GitHub #1544).
- **Checked by `zig build lint-refcount`** (part of `zig build test`; tools/lint_refcount.zig):
  no direct `.parent_node =` writes outside NodeBase's setter, and no counted reference stored in
  node state (back links stay raw). Its baseline only goes down.
- **A State level that comes to own something says so.** `pub const plain_teardown` on an impl's
  InternalState declares what the level's own teardown does (src/dom/plain_teardown.zig, GitHub
  #680). A new field that owns memory, a handle or an entry elsewhere takes the declaration away or
  adds its release there, and a fact that gives a node more to end leaves a mark in a word
  `refusedBy` reads. No declaration is the safe answer: the full chain. The Debug audit stops the
  first test that frees such a node wrongly.

## Checks name their site

**A check in src/ is `invariant.assert(ok, @src())`, `invariant.fail(@src(), "<what>")` or
`invariant.unexpected(err, @src())` - never `std.debug.assert` or a bare run-time `unreachable`**
(lane assert1, queue 273, [ruling assert1-1]). In ReleaseSafe, LLVM tail-merges a function's
identical panic calls: its std.debug.assert and `unreachable` failures share one call whose DWARF
line is 0, so a crash names no check (Sentry NATIVE-2; codeberg.org/ziglang/zig/issues/37915).
src/base/invariant.zig calls one function per site, and the panic message names it:
`assertion failed at dom:frame_timing.zig:734:5 in queueLongAnimationFrameEntry`. Every mode
keeps std.debug.assert's semantics (ReleaseFast: the optimizer's assumption, the same machine code).

- `fail`'s `what` is the invariant in words, one line, never empty ("absolute units returned
  above"); `unexpected` replaces `catch unreachable` and names the error.
- Read an assert crash's MESSAGE first: Zig's own symbolizer drops inline callers, so the trace's
  first frame reads invariant.zig's `assert`. `fail` and `unexpected` are a direct call at the
  site, exact in the trace too; the distinct pc of an assert resolves with an inline-aware
  symbolizer (atos -i, llvm-symbolizer, the panic-sites tool).
- Outside every function body (a container-level initializer, a field default, a comptime block)
  a check runs at compile time: there it is `@compileError("<what>")`, never counted; so is a prong
  only a comptime-known operand could choose. A check in a test stays as it is.
- **Checked by `zig build lint-invariants`** (part of `zig build test`; tools/lint_invariants.zig):
  the std.debug.assert and run-time `unreachable` left, per file and kind, against
  `tools/invariants_baseline.txt`, which only goes down; an alias of std.debug.assert fails.

## Functions that are inline for their speed

A function that is inline for its speed alone is `callconv(hot)` (src/invariant), not `inline fn`: a Debug build then compiles it once and calls it, and a
release build inlines it as before. One that must be inline says why in a line `// inline: <why>` directly above (`zig build lint-inline`, GitHub #1813).

## Memory

Four families, four tools:

| Family | Measure with |
|--------|--------------|
| Browser heap (`.node`, `.satellite`, `.objects`, `.bytes`) | `std.testing.allocator`, `gc_bench` columns, `--memory-map`, test runner `standalone_heap_*` |
| Host / process-wide Zig pools | `std.testing.allocator`, `gc_bench` `zig-side MB` |
| C++ `Global<T>` handles | `leaks --atExit`, live-handle counters |
| V8's own heap | `v8_Isolate_GetHeapUsage` |

**A leak invisible to (1) is usually (3).** This migration fixed 635,764 leaked
handles while the suite was green throughout.

### Browser heap partitions — a family's partition is decided by what it holds

Every Browser owns a reserved 4-partition heap (`src/runtime/browser_heap.zig`,
`src/runtime/heap/`). **A family's partition is decided by what it holds**
(allocator-hardening design §§1.2, 3.1):

| Partition | Holds | Properties |
|-----------|-------|------------|
| `.node` | Node `State` blocks (in the lower half of the cage, keyed by size class, node kind, and per-Browser random bucket) | Window agent only (lock-free, owner-checked), full zero/verify, task-scoped quarantine |
| `.satellite` | Node-linked satellites (rare data, node event listener lists, attribute entry blocks, observer registrations, slot state, `ElementStyle`; upper half of the cage) | Window agent only (lock-free, owner-checked), full zero/verify, task-scoped quarantine, 200 ms idle decommit |
| `.objects` | Non-node `State` blocks, `Instance` slots, and pointer-bearing general blocks (including V8 per-Browser/per-agent Zig records) | Multi-agent (per-agent lock-free cache + shared mutex), zero/verify (up to 1 KiB in production), task-scoped quarantine |
| `.bytes` | Page-controlled pointer-free bytes (`u8`/`u16`/`u32` buffers, strings, Brotli/zlib codec callbacks, typed arrays) | Multi-agent (per-agent lock-free cache + coalescing large-run pool), no quarantine, no production zeroing |

- **Alignment decides `.bytes` vs `.objects` in the general allocator**
  (`src/runtime/heap/general.zig`): requests with alignment `< @alignOf(usize)`
  route to `.bytes`; alignment `>= @alignOf(usize)` routes to `.objects`.
- **Never declare a pointer-bearing field with `align(1)`, `align(2)`, or `align(4)`**:
  lowering a pointer-bearing struct's alignment below `@alignOf(usize)` would misroute
  it into `.bytes` (no zeroing, no quarantine). Enforced at 0 by
  `zig build lint-pointer-align` (part of `zig build test`).
- **Never call `std.heap.c_allocator`, `std.heap.smp_allocator`, or `std.heap.page_allocator`
  directly in `src/` outside `src/platform/`**: thread the Browser's / agent's / realm's
  allocator instead. Genuine process-wide or C-ABI boundary sites carry a reviewed
  `// direct-allocator: <why>` (or `// page-allocator: <why>`) comment directly above
  the line. Enforced by `zig build lint-direct-allocator` and `zig build lint-page-allocator`
  (part of `zig build test`).
- **Observability:** `--memory-map` (`gc_bench`; `src/browser/memory_map.zig`)
  prints the per-interface byte table (count, state, slot, satellite bytes) and the
  4-partition heap summary; `gc_bench` prints per-partition MB and quarantine KB columns;
  tooling builds (`Debug` / `-Dheap-alloc-log=true`) emit Darwin `malloc_logger` callouts
  with synthetic per-partition zone tags (no `malloc_zone_t`).

### Zig side

`defer` at the point of allocation, `errdefer` on error paths, thread the
allocator through the call chain, no global state.

**`ArenaAllocator.free` is a no-op.** An arena serving a hot path is a leak
until teardown, invisible to both `std.testing.allocator` and `mstats()`.

**An object's end asks what was done, never `hasEngine()`.** Whether an owner
or a wrapper ends a child is known when the child is made: note it there
(`same_object.KeptChild`, a `traced` flag) and read the note in `deinit` or
`deinitOwn`. `hasEngine()` is false in a context that never had an engine and
in a realm that the collector took, and an end that frees by it frees twice in
the second; `zig build lint-impls` refuses it there
([lesson](../docs/lessons/architecture-an-end-asks-what-was-done-not-what-is-there.md)).

### The C++ seam — where the bugs are

The wrapper heap-allocates a `Global<T>` wherever V8 returns a borrowed
`Local<T>`. Every `v8_*` call returning a pointer allocates, and **the caller
owns it**. One wrong assumption here leaked in ~20 places at once, on the DOM's
hottest paths.

- Returned `*Context` / `*Object` / `*Value`: dispose it, or don't acquire it.
  **Prefer not acquiring** — moving acquisition past the early returns needs no
  proof about what the callee retains.
- Before disposing, **prove** the callee doesn't retain it. Two use-after-frees
  shipped from guessing.
- Gate any "safe to dispose" decision on an **allowlist** predicate whose
  default is the safe answer. Blocklists are wrong by default over an open set
  of types.
