//! The collection after a main frame's navigation: a V8 BUILD option,
//! `-Dv8-navigation-collection-mb` (declared by engine_build.zig).
//!
//! When a page navigates, what the page it left held is garbage, and V8 is
//! told so as Blink tells it: Isolate::ContextDisposedNotification, from the
//! old realm's end (protocol_realms.zig `notifyContextDisposed`; Blink's
//! LocalWindowProxy::DisposeContext -> V8GCForContextDispose::
//! NotifyContextDisposed, third_party/blink/renderer/bindings/core/v8/
//! v8_gc_for_context_dispose.cc:65-91, Chromium 157.0.8103.50). V8 15.7 does
//! not collect for it: with its preconfigured old generation - Chrome's
//! default - the notice resets no allocation limit and only tells the memory
//! reducer, whose first collection comes 30 s later (src/heap/heap.cc:
//! 1795-1820; flag gc_memory_reducer_start_delay_ms). So pages left one
//! after another stay until V8's own limit is reached - 64 MB of heap and
//! reported external memory, which ten documentation pages in one tab do not
//! reach: they ended at 103 MB of footprint where V8 13.1, which reset its
//! limits at the notice and collected every other page, ended at 75.
//!
//! Blink has one more step at that point, for a device short of memory
//! (v8_gc_for_context_dispose.cc:69-87, Android): when the page being left
//! used much memory - OomInterventionImpl::Check found the renderer near its
//! limits and called V8GCForContextDispose::SetForcePageNavigationGC
//! (third_party/blink/renderer/controller/oom_intervention_impl.cc:164-166),
//! "so that the memory usage of the two pages would not overlap"
//! (v8_gc_for_context_dispose.h:56-59) - and the main frame will be reused
//! (WindowProxy::kFrameWillBeReused), it sends V8 a critical memory-pressure
//! notice, once, at the main frame's context disposal.
//!
//! This is that step, for a build configured for little memory:
//!
//!   - WHEN: a top-level realm ended because a navigation gave its navigable
//!     a new Window (its WindowProxy was handed on: the frame is reused).
//!     Never for a frame's realm, a page that closed, a tab or a Browser
//!     that ended - nothing is reused there - and never for a page the
//!     back/forward cache keeps, whose realm does not end. What becomes of
//!     those when the cache lets them go is below.
//!   - IF: V8's heap and the DOM then hold at least the threshold - Crane's
//!     "the page being left used much memory". What is measured is what V8
//!     counts toward its own limit: v8::HeapStatistics used_heap_size +
//!     external_memory - the size of the objects in its heap, live or not
//!     yet collected, plus its ArrayBuffer backing stores - and the DOM
//!     memory the agent reports (external_memory.zig, what V8 was last told
//!     of it), which HeapStatistics does not show. Blink's figure is the
//!     renderer's whole footprint (OomInterventionImpl::Check reads the
//!     process's private footprint, oom_intervention_impl.cc), its DOM on
//!     V8's C++ heap. The DOM was left out until lane tmpl1 (2026-11-20):
//!     a page heavy in DOM and light in script reached the threshold late,
//!     and realms that hold less heap - lane tmpl1's, interface objects
//!     built on first use - could leave uncollected a page that the same
//!     page with a bigger heap had collected (the cost window of 2026-11-20
//!     read load.docs, load.app and memory.page-growth 10 to 32% higher at
//!     the chain's end). The table below was measured without it.
//!   - WHAT: one critical memory-pressure notice (protocol_agents.zig
//!     `notifyMemoryPressure`): the agent's background compiles end first -
//!     a compile job still running holds the page it compiles, and the
//!     collection would take none of it (GitHub #546) - then V8 collects
//!     everything, the finalizers of what it found dead run, the trees they
//!     queued are torn down.
//!   - WHERE: the agent's next engine-task step (worker_realm.zig
//!     `runEngineTasks`), not inside the realm's end as Blink's
//!     DisposeContext sends it: Crane's finalizers and queued teardowns may
//!     not run with a DOM algorithm on the stack, and by then the old
//!     realm's context is weak, so the collection takes the page that was
//!     left.
//!   - ONCE per disposal; a critical notice the host sends in between (a
//!     Browser's own, at a page's end) pays it.
//!
//! The threshold is the build's, in megabytes:
//!
//!     -Dv8-navigation-collection-mb=<n>     0: never
//!
//! Not given: `default_mb`, 16, when the build's young generation is limited
//! (young_generation.zig: the default, 8 MB semispaces - the configuration
//! for little memory), and never when the young generation is V8's own
//! (-Dv8-young-generation-mb=0: a desktop build, where Chrome sends nothing
//! but the disposal notice).
//!
//! Measured (lane v8up b7, chat.local, the 8 MB default, x7 alternating; end
//! memory in MB and time per navigation, against no collection):
//!
//!   | threshold      | load.news  | load.docs   | load.app   | page-growth | time          |
//!   |----------------|------------|-------------|------------|-------------|---------------|
//!   | never          | 55.6       | 103.2       | 79.4       | 64.4        |               |
//!   | 32 MB          | 55.6       | 105.2       | 79.5       | 64.3        | never reached |
//!   | 16 MB          | 33.8       | 61.5        | 46.9       | 41.0        | +0.3 to +2.2% |
//!   | every disposal | 23.6       | 39.3        | 28.3       | 24.6        | +7.6 to +21%  |
//!   | main, V8 13.1  | 48.8       | 74.9        | 56.0       | 69.5        |               |
//!
//! At 16 MB one notice is sent in about ten pages, 2.4 to 7 ms each.
//!
//! THE PAGES THAT THE BACK/FORWARD CACHE LETS GO (GitHub #2147). The realm of a page that the cache keeps ends when the cache lets the page
//! go, some pages later, and once the cache is full each page that a tab opens has another one go. Until December 27, 2026 nothing was owed
//! for them, and a crawl of small pages had 120 of them in the heap before V8's own limit was reached. Then each had the notice above: two
//! full collections at once, in the first turns of a page that was loading, and what they marked was all that the cache still kept.
//!
//! They have one collection now, which V8 marks beside the page that is there, on other threads and in steps, and ends in one pause: a
//! moderate notice (protocol_agents.zig `notifyMemoryPressure`), with a young collection before it (young_rounds.zig `beforeSteps`). It is
//! asked for once they hold a part in thirty-two of what the agent holds, and that the threshold (`isDue`): nearly every page by itself,
//! and small ones together. One that goes while V8 marks waits for the next (`LetGo`). What they hold is an estimate: of the DOM what the
//! nodes of their documents have if each has as much as any other (dom.refcount.documentHolds), and of V8's heap an equal part for each
//! page.
//!
//! Measured on arm64 Linux, a tab that goes from page to page without a pause, whose script looks at each row (seven nodes): the instructions
//! of the whole browser for a page, in millions, and its most memory in MB.
//!
//!   | the collection                    | 1,000 rows | 4,000 rows |
//!   |-----------------------------------|------------|------------|
//!   | two at once, for each page        | 54.5, 82   | 306, 121   |
//!   | in steps, for each page           | 37.4, 81   | 181, 120   |
//!   | the same, with no young one first | 37.5, 78   | 229, 121   |
//!   | in steps, for 8 MB                | 39.8, 85   | 131, 127   |
//!   | in steps, for 16 MB               | 32.0, 92   | 102, 139   |
//!   | in steps, for 32 MB               | 29.2, 96   | 95, 153    |
//!   | by V8's own limits                | 29.3, 96   | 79, 187    |
//!   | no page is kept                   | 25.1, 83   | 77, 93     |
//!
//! To wait for more is cheaper still, and what waits is memory that the browser holds for nothing: the suite's row of such pages (load.kept,
//! 32 MB on a Mac) held 22 % more with 8 MB, and 57 % with 16. A page with a process of its own needs none of this: its end frees it.
//!
//! None of the three browsers collects at once for each such page. WebKit counts a tenth of its heap as dropped with each document that goes,
//! which hastens its next full collection (Source/WebCore/bindings/js/WindowProxy.cpp, collectGarbageAfterWindowProxyDestruction;
//! Source/JavaScriptCore/heap/Heap.cpp, reportAbandonedObjectGraph). Gecko waits four seconds for others to come and collects their zones in
//! idle time (dom/base/CCGCScheduler.cpp, PokeGC). Blink tells V8 that the context has gone, as above. (WebKit's and Gecko's main, read
//! December 28, 2026.) The page that a tab leaves without the cache is another matter: it goes before the next one is made, when little else
//! lives. In steps the page behind one of 16,000 rows took 15.5 ms, and 12.9 with the notice above.

const std = @import("std");
const adapter_options = @import("adapter_options");
const young_generation = @import("young_generation.zig");

/// THE DEFAULT threshold, megabytes, for a build whose young generation is
/// limited and that does not say. One constant.
pub const default_mb: u32 = 16;

/// What this build was given: `-Dv8-navigation-collection-mb` (null: not
/// given).
pub const requested_mb: ?u32 = adapter_options.navigation_collection_mb;

/// This build's threshold, in bytes of the objects in V8's heap plus its
/// ArrayBuffer backing stores; null: no collection is sent after a
/// navigation.
pub const threshold: ?usize = thresholdFor(requested_mb, young_generation.limit != null);

/// Whether pages that the back/forward cache let go, which hold `theirs` of `all` that the agent holds, are due a collection. `least` is the
/// agent's threshold.
pub fn isDue(least: usize, theirs: usize, all: usize) bool {
    return all >= least and theirs >= all / 32;
}

/// The pages that the back/forward cache has let go and that wait for a collection (IsolateTemplates.let_go).
pub const LetGo = struct {
    waiting: Pages = .{},
    /// Those that went since a collection in steps was asked for, which may not find them. Null while none is under way.
    since: ?Pages = null,

    pub const Pages = struct {
        count: usize = 0,
        /// Of the DOM's memory.
        dom: usize = 0,
    };

    /// One more, whose documents hold `dom`.
    pub fn add(self: *LetGo, dom: usize) void {
        const pages = if (self.since) |*since| since else &self.waiting;
        pages.count += 1;
        pages.dom += dom;
    }

    /// What those hold that wait, in an agent with `pages` other ones and `heap` bytes of V8's heap and the buffers of all.
    pub fn holds(self: *const LetGo, heap: usize, pages: usize) usize {
        if (self.waiting.count == 0) return 0;
        return self.waiting.dom + heap / (self.waiting.count + pages) * self.waiting.count;
    }

    /// A collection in steps has been asked for. It takes them all.
    pub fn asked(self: *LetGo) void {
        self.* = .{ .since = self.since orelse .{} };
    }

    /// A full collection is about to take what it has found dead. Whether pages wait from here on, which went while it marked. (Of a collection
    /// of V8's own they are not known.)
    pub fn collected(self: *LetGo) bool {
        self.* = .{ .waiting = self.since orelse .{} };
        return self.waiting.count != 0;
    }
};

/// The threshold of a build given `requested` megabytes (null: not given; 0:
/// never) whose young generation is limited or not.
pub fn thresholdFor(requested: ?u32, young_generation_limited: bool) ?usize {
    const megabytes = requested orelse (if (young_generation_limited) default_mb else return null);
    if (megabytes == 0) return null;
    return @as(usize, megabytes) * 1024 * 1024;
}
