//! [memory_limit] The cage budget: every agent's share of V8's one
//! pointer-compression cage (GH #422, lane oom422; [rulings oom422-1,
//! oom422-2]).
//!
//! The linked V8 (15.7.112.43) keeps every isolate's heap in ONE 4 GiB
//! reservation: it is built V8_COMPRESS_POINTERS_IN_SHARED_CAGE with
//! V8_ENABLE_SANDBOX (the archive's include/v8-gn.h), so there is one
//! isolate group and IsolateGroup::CanCreateNewGroups() is false
//! (src/init/isolate-group.h:115). V8 checks each isolate against its own
//! ceiling only (src/heap/heap.cc:495 Heap::CanExpandOldGeneration); nothing
//! sums them. When the sum outgrows the cage, a page allocation fails, the
//! last-resort collection calls the asking isolate's NearHeapLimitCallback
//! once (heap.cc:1321 CollectAllAvailableGarbage), the retry fails again and
//! V8 ends the process (src/heap/heap-allocator.cc:537 "CALL_AND_RETRY_LAST").
//! Measured (lane oom422, both OSes, 3 of 3 runs each): four Browsers that
//! each hold 1 GiB - each under its own 1400 MiB ceiling - end the process
//! at the fourth, #418's callback installed and called. No callback can save
//! that allocation: it has to succeed, and no other agent's memory can be
//! freed in time.
//!
//! Chrome has no in-process answer to copy: a renderer process has a cage of
//! its own (V8 BUILD.gn:672, the shared cage per process; the sandbox needs
//! it, BUILD.gn:776), every isolate in it is sized by gin
//! (gin/isolate_holder.cc getDefaultIsolateParams: ConfigureDefaults, up to
//! the whole 4 GiB), and an exhausted cage crashes that renderer and its
//! tabs (Blink v8_initializer.cc ReportV8OOMError: OOM_CRASH). Crane runs
//! every Browser in one process, so the cage is never allowed to fill: each
//! agent's heap ceiling is a GRANT from this budget, and the grants never
//! sum past it. V8 enforces each ceiling (Heap::CanExpandOldGeneration;
//! Heap::MaxReserved), so heap growth cannot exhaust the cage. An agent that
//! needs more asks at its ceiling, in its NearHeapLimitCallback
//! (memory_limit.zig), and one the budget cannot hold is the agent that
//! asked: it is killed as #418 kills an agent at its own limit (HTML 8.1.4.5
//! "Killing scripts"), and its Browser crashes as a Chrome renderer would.
//!
//! A grant is what the agent can commit next, never more:
//! - its old generation's ceiling, which starts at its share of what the
//!   budget has free (`shareOfFree`: half for the process's first agent, an
//!   eighth after), at most V8's own ceiling and at least `floor_old_bytes`
//!   ([rulings oom422-4, oom422-6]): the process's first agent pages exactly as before,
//!   and four Browsers loading at once all start well above what an
//!   ordinary page holds, because an ask is expensive - under a ceiling V8 clamps its
//!   next collection halfway to it, and the global limit (twice the ceiling)
//!   the same way (heap-controller.cc:184-207 BoundAllocationLimit), and each
//!   ask at a ceiling is V8's last-resort collection, which clears the
//!   compilation cache (heap.cc:1265 FreeCachesOnMemoryPressure): at a
//!   128 MiB start the perf suite's streams.reader ran 36% more
//!   instructions (lane oom422, Linux job 5bc7bd0b5). An ask doubles the
//!   ceiling, or takes its share of what is free, up to the agent's own cap;
//! - its young generation at its current semispace and one growth step: V8
//!   cannot cap the young generation after the isolate is made
//!   (ResourceConstraints is read once, heap.cc ConfigureHeap), but grows it
//!   only at a collection, by semi_space_growth_factor 2 from 1 MiB
//!   (heap.cc:3752 ExpandNewSpaceSize, heap.cc:4944-4951 ConfigureHeap), so a collection's epilogue charges the next
//!   step before V8 can take it. How far it may ever grow is settled at the
//!   agent's start, by what is free then (`youngMaxAt`).
//!
//! A grant is a promise, and most agents use little of theirs: the process's
//! first one is promised 1400 MiB. So a budget that is all granted is no
//! reason to end an agent (GitHub #1243: with young generations of 96 MB, ten
//! busy tabs that held 600 MB together were enough for one to be ended). Who
//! needs more then has it from, in this order:
//! 1. its own promise: a young generation's step comes off the ceiling of the
//!    agent's old one, as far as that has no use for it (`spareOld`);
//! 2. the overdraft (`overdraftOf`);
//! 3. for a step, its own promise once more, now down to the least that V8 can
//!    work in (`Keep.least`): that costs it collections, and nobody has to wait;
//! 4. the others. While anyone waits, or the budget is overdrawn (`wanted`),
//!    every agent gives what it has to spare back at its next collection, a
//!    young one too, of which a busy agent has many in a second; an idle one
//!    is nudged. The agent waits for them, `waitNs` at most: its page stands
//!    still for that moment in the middle of its script, and goes on.
//! An agent that gets nothing of all this is the asker that the budget cannot
//! hold: what the others have, they use.
//!
//! A grant comes back at the agent's end, and - while the budget is SHORT -
//! after a full collection that leaves the ceiling over eight times the live
//! heap, lowered to four times it. Short is a passing demand, not a state of
//! the budget: an ask, an admission or a young step the budget could not
//! answer in full sets it, and the next ceiling given back clears it. (With
//! a 75%-granted rule, four Browsers' starts put the process under pressure
//! at once, every later full collection lowered their ceilings, and the
//! seven-site mix asked 16 times; with "short until a quarter is free" the
//! starts kept it set and every collection reclaimed: lane oom422's
//! four-Browser measurements, 57e9c7b3c and c96e7362d.) An idle agent
//! collects only when asked, so an ask or an admission the budget cannot
//! answer also NUDGES the other agents (a young step does so only once it
//! has waited a while: it is small, and a busy agent's own collection
//! answers it sooner): V8's moderate memory-pressure
//! notice, which V8 takes from any thread and answers on the agent's own
//! with an incremental collection (memory_limit.zig, protocol_agents.zig
//! nudgeAgents).
//!
//! Several cages (one isolate group per Browser) would be Chrome's shape but
//! not its blast radius - an exhausted group still ends the process - and
//! need a V8 rebuild without the shared cage: a 0.2 capacity question, not
//! built (docs/lessons/architecture-one-shared-pointer-compression-cage-is-
//! one-budget-not-one-limit-per-agent.md).

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const ffi = @import("ffi.zig");
const young_generation = @import("young_generation.zig");

pub const mib: usize = 1024 * 1024;

/// V8's pointer-compression cage (15.7.112.43 include/v8-internal.h:167
/// kPtrComprCageReservationSize).
pub const cage_bytes: usize = 4096 * mib;
/// The read-only space's reservation at the cage's base (gni/v8.gni:270
/// v8_contiguous_compressed_ro_space_size_mb; isolate-group.cc
/// IsolateGroup::Initialize).
pub const read_only_bytes: usize = 16 * mib;
/// What no grant covers: the page pool's large pages (max_large_page_pool_size
/// 32 MB, src/flags/flag-definitions.h), the cage's fragmentation under large
/// objects, a killed agent's unwinding raises (memory_limit.zig: 4 x 16 MiB)
/// and what V8 allocates past its ceiling on purpose (AlwaysAllocateScope).
/// Not the one piece that an agent asks for at its ceiling
/// (memory_limit.piece_room, up to 1 GiB): that is there where the agents hold
/// less than they were granted, as nearly always, and where it is not V8 ends
/// the process, as it did for want of the raise.
pub const headroom_bytes: usize = 256 * mib;
/// The budget of a process: 3,824 MiB.
pub const production_capacity: usize = cage_bytes - read_only_bytes - headroom_bytes;
/// How far past its capacity the budget lets an ask or a young generation's
/// step go while the other agents give back what they have to spare
/// (`wanted`): a 32nd of it (119 MiB of the production budget, under half
/// the headroom). An admission never goes past the capacity (it waits
/// instead), and grants never sum past capacity plus this - 3,943 MiB of
/// the cage's 4,080 beyond its read-only reservation.
pub fn overdraftOf(capacity: usize) usize {
    return capacity / 32;
}

/// The least old-generation ceiling an agent starts at or is lowered to:
/// 6 MiB, so that after a first agent at V8's own ceiling the budget still
/// holds 200 idle agents ([rulings oom422-1, oom422-4]).
pub const floor_old_bytes: usize = 6 * mib;
/// A ceiling more than this many times the live heap, after a full
/// collection while the budget is short, is lowered ...
pub const reclaim_above: usize = 8;
/// ... to this many times it.
pub const reclaim_to: usize = 4;
/// How long an admission waits for the budget before it refuses the agent,
/// and an agent that needs more before it is ended (`Budget.waitNs`).
pub const production_wait_ns: u64 = 2 * std.time.ns_per_s;
/// How often the agents are nudged at most, and how long who waits leaves it to
/// the collections that the others make by themselves.
const between_nudges_ns: u64 = 100 * std.time.ns_per_ms;
/// The young generation that every agent may have, however many share the
/// process, unless the build says less: semispaces of 8 MiB.
pub const shared_young_bytes: usize = 24 * mib;
/// V8's own old-generation ceiling when the isolate is given none: 700 MB
/// times kSystemPointerSize / 4 (15.7.112.43 heap.cc ConfigureHeap), 1400 MiB
/// on 64-bit - an agent's cap without an AgentOptions.memory_limit.
pub const v8_default_old_bytes: usize = 1400 * mib;
/// The least a grant at an ask is worth making: less, and the agent is the
/// asker the budget cannot hold.
pub const min_raise_bytes: usize = 4 * mib;
/// V8's first semispace: DefaultMinSemiSpaceSize's 512 KiB raised to 1 MiB
/// unless --optimize-for-size (15.7.112.43 heap.cc:4944-4951 ConfigureHeap;
/// young_generation.zig min_semispace_bytes).
pub const initial_semispace_bytes: usize = young_generation.min_semispace_bytes;
/// V8's semi_space_growth_factor (flag-definitions.h; at least 2).
pub const semispace_growth: usize = 2;
/// The young generation of the scavenger's heap: two semispaces and a new
/// large-object space of one semispace's capacity (heap.cc
/// ExpandNewSpaceSize: new_lo_space()->SetCapacity(TotalCapacity());
/// Heap::MaxReserved).
pub const young_spaces: usize = 3;
/// NormalPage::kPageSize: semispace capacities are whole pages.
pub const page_bytes: usize = 256 * 1024;

/// An agent's share of what the budget has free, at most V8's own ceiling:
/// half of it while less than an eighth of the budget is granted (the
/// process's first agent: its Browser pages as before #422), an eighth of
/// it after ([ruling oom422-6], replacing oom422-4's half) - enough for an
/// ordinary page (the seven-site mix's Browsers hold 20 to 150 MiB), while
/// the starts of four Browsers and their pages' workers leave the budget
/// room for their young generations' steps.
///
/// At half, the four Browsers' windows alone took 1400 + 1209 + 601 + 297
/// MiB: the budget reached its capacity on real sites too, workers started
/// at 8 to 28 MiB, and the reclaims that answered lowered busy Browsers'
/// ceilings - on a heap-heavy synthetic mix +56% CPU against the base, a
/// worker killed at its start, its page stalled (lane oom422's four-Browser
/// ABAB runs, 2026-12-14).
///
/// THE KNOWN COST of an eighth ([ruling oom422-6]) WAS V8 15.7's. In 16.0 an
/// agent's ceiling no longer says how far its heap may grow until the next full
/// collection: that is the same for every heap (heap_growth.zig). (These four
/// Browsers have not been measured again.) In 15.7 a ceiling below V8's
/// default changed V8's pacing - the next full collection's limit was the
/// live heap times a growing factor whose most was 1.3 at a 256 MiB ceiling
/// or less against 1.75 at the default 1400 MiB (15.7.112.43
/// src/heap/heap-controller.cc:96-126 MaxGrowingFactor). Browsers after the
/// first, at 254 to 326 MiB, churning a heap-heavy synthetic mix ran +40%
/// full collections, +7% page time and +19% process CPU against the base,
/// where every agent has 1400 MiB; the same machinery with every start at
/// 1400 MiB matched the base, and the seven live sites showed nothing beyond
/// their noise (lane oom422's ABAB runs, 2026-12-14). No split of one cage
/// gives later agents V8's pacing; a cage per Browser (several isolate
/// groups) would, and is a 0.2 question (docs/lessons/
/// architecture-one-shared-pointer-compression-cage-is-one-budget-not-one-limit-per-agent.md).
fn shareOfFree(granted: usize, capacity: usize) usize {
    const divisor: usize = if (granted < capacity / 8) 2 else 8;
    return @min(v8_default_old_bytes, (capacity -| granted) / divisor);
}

/// The old generation's ceiling an agent starts at: its share of what is
/// free, at least the floor - never past `cap`, its own
/// (AgentOptions.memory_limit, or V8's) ([rulings oom422-4, oom422-6]).
pub fn startOld(cap: usize, granted: usize, capacity: usize) usize {
    return @min(cap, @max(floor_old_bytes, shareOfFree(granted, capacity)));
}

/// The ceiling an agent at `current` asks for: twice it, or its share of
/// what is free when that is more - never past `cap`.
pub fn raiseTarget(current: usize, cap: usize, granted: usize, capacity: usize) usize {
    if (current >= cap) return current;
    return @min(cap, @max(current *| 2, shareOfFree(granted, capacity)));
}

/// What a ceiling is lowered to after a full collection that left `live`
/// bytes, while the budget is short; null to keep it.
pub fn reclaimTarget(ceiling: usize, live: usize, cap: usize) ?usize {
    const floor = @min(cap, floor_old_bytes);
    if (ceiling <= @max(floor, live *| reclaim_above)) return null;
    return @max(floor, live *| reclaim_to);
}

/// What an old generation keeps of its ceiling when it gives of it.
/// - `twice` its heap leaves V8 room to work in: it collects at the latest
///   halfway to a ceiling (15.7.112.43 src/heap/heap-controller.cc
///   BoundAllocationLimit), so here when the heap has grown by a half.
/// - `least`, a quarter above its heap, is as low as V8 itself lets a ceiling go
///   (Heap::RestoreHeapLimit). It collects when the heap has grown by an eighth.
pub const Keep = enum { twice, least };

/// What an agent's old generation was promised, `ceiling`, and has no use for:
/// what that has above the heap, `used` bytes of objects, and what it keeps
/// beside them, above the pages that hold them, `pages`, and above the floor. The
/// pages are in the cage whatever is promised: what they fill is not there for
/// another agent.
pub fn spareOld(ceiling: usize, used: usize, pages: usize, cap: usize, keep: Keep) usize {
    const kept = switch (keep) {
        .twice => used *| 2,
        .least => used +| used / 4,
    };
    return ceiling -| @max(@min(cap, floor_old_bytes), kept, pages);
}

/// The most that an agent's young generation may ever come to, settled at its
/// start because V8 reads it once: the build's, `most`, where sixteen agents
/// could have as much of what is `free` then; else half of it, and half of
/// that, but never less than `shared_young_bytes`. So a process's first tabs
/// have young generations as large as Chrome's where a build asks for that, and
/// where many share the cage, those that come later have what it can hold for
/// all of them.
pub fn youngMaxAt(most: usize, free: usize) usize {
    var max = most;
    while (max > shared_young_bytes and max > free / 16) max /= 2;
    return max;
}

/// The young generation's charge: what it can commit before V8 can grow it
/// again - its spaces at one growth step past `semispace` (the semispaces'
/// current capacity), never past `max_young` (its share of V8's
/// MaxReserved).
pub fn youngCharge(semispace: usize, max_young: usize) usize {
    const max_semispace = max_young / young_spaces;
    return @min(max_semispace, semispace *| semispace_growth) * young_spaces;
}

/// A semispace capacity as V8 reports it - allocatable bytes, a little under
/// its pages - back in whole pages.
pub fn semispacePages(capacity: usize) usize {
    return std.mem.alignForward(usize, capacity, page_bytes);
}

/// The young generation's charge of an agent just made: V8 starts every
/// semispace at `initial_semispace_bytes`. `max_young` is the build's
/// (young_generation.zig), or V8's own when the build sets none.
pub fn startYoung(max_young: usize) usize {
    return youngCharge(initial_semispace_bytes, max_young);
}

/// The young generation's most, for this build: what young_generation.zig
/// gives every isolate, or V8's scavenger default (heap.cc
/// DefaultMaxSemiSpaceSize: 32 MiB semispaces on 64-bit) when it gives none.
pub fn buildMaxYoung() usize {
    return maxYoungOf(young_generation.limit);
}

/// The same of a limit in bytes; null: V8's own sizing.
pub fn maxYoungOf(limit: ?usize) usize {
    const bytes = young_generation.maxYoungGenerationBytes(limit);
    return if (bytes != 0) bytes else 32 * mib * young_spaces;
}

/// How many idle agents the budget holds: the first at its start, every
/// other at the floor - where an idle agent ends once a nudge's collection
/// has reclaimed its start (`reclaimTarget`: an idle Browser's live heap is
/// about 1 MiB). The admission the policy promises; the ruling's bar is 200.
pub fn idleAdmission(capacity: usize, max_young: usize) usize {
    const young = startYoung(max_young);
    const first = startOld(v8_default_old_bytes, 0, capacity) + young;
    if (first > capacity) return 0;
    return 1 + (capacity - first) / (floor_old_bytes + young);
}

/// One budget: its capacity, what is granted of it, and its counts.
/// Shared by every agent of the process, from every thread, without a lock:
/// a grant is one compare-and-swap; an admission waits on `changes`.
pub const Budget = struct {
    capacity: std.atomic.Value(usize),
    wait_ns: std.atomic.Value(u64) = .init(production_wait_ns),
    granted: std.atomic.Value(usize) = .init(0),
    /// Asks and admissions it could not answer in full, cumulative.
    refusals: std.atomic.Value(usize) = .init(0),
    /// Asks at a ceiling (each a last-resort collection), cumulative.
    asks: std.atomic.Value(usize) = .init(0),
    /// Nudges sent (each to every other live agent), cumulative.
    nudges: std.atomic.Value(usize) = .init(0),
    /// The isolates that have taken their grants, cumulative (memory_limit.install):
    /// each that an agent got, at its start or since. engine.diagnosticCounters'
    /// `engine_agents_made`.
    isolates: std.atomic.Value(usize) = .init(0),
    /// Moves at every give (`wake`), for the futex wait of an admission and of an
    /// agent that needs more.
    changes: std.atomic.Value(u32) = .init(0),
    /// What those miss who wait now, together.
    missing: std.atomic.Value(usize) = .init(0),
    /// When the last nudge was sent (the platform's monotonic clock, ns).
    nudged_at: std.atomic.Value(u64) = .init(0),
    /// An ask, an admission or a young generation's step got less than it
    /// wanted, and no ceiling has been given back since (`reclaimed`): full
    /// collections reclaim.
    short: std.atomic.Value(bool) = .init(false),
    /// engine.EngineOptions.agents_end_together: how much an agent that does not
    /// hear of its end may still have (memory_limit.mostRaises).
    agents_end_together: std.atomic.Value(bool) = .init(false),
    /// Test builds: agents checked in the middle of their end, and how many
    /// of them a nudge would still have reached (memory_limit.uninstall).
    ending_checks: std.atomic.Value(usize) = .init(0),
    ending_nudgeable: std.atomic.Value(usize) = .init(0),

    pub fn noteEndingNudge(self: *Budget, nudgeable: bool) void {
        _ = self.ending_checks.fetchAdd(1, .monotonic);
        if (nudgeable) _ = self.ending_nudgeable.fetchAdd(1, .monotonic);
    }

    pub fn grantedBytes(self: *const Budget) usize {
        return self.granted.load(.monotonic);
    }

    pub fn capacityBytes(self: *const Budget) usize {
        return self.capacity.load(.monotonic);
    }

    /// How long who needs more waits for what the others give back.
    pub fn waitNs(self: *const Budget) u64 {
        return self.wait_ns.load(.monotonic);
    }

    /// What the agents are to give back of what they have to spare, at their next
    /// collections: what others wait for, and what is granted past the capacity.
    pub fn wanted(self: *const Budget) usize {
        return self.missing.load(.monotonic) +| (self.grantedBytes() -| self.capacityBytes());
    }

    /// Have every other agent collect, once in a tenth of a second whoever asks for
    /// it: what one such collection gives back is there for all who wait, and a
    /// full collection of every agent is the dearest thing that there is to ask.
    pub fn nudge(self: *Budget, others: Others) void {
        const now = platform.monotonicNow().ns;
        const last = self.nudged_at.load(.monotonic);
        if (last != 0 and now -| last < between_nudges_ns) return;
        if (self.nudged_at.cmpxchgStrong(last, now, .monotonic, .monotonic) != null) return;
        if (others.nudge(others.except)) _ = self.nudges.fetchAdd(1, .monotonic) else self.nudged_at.store(last, .monotonic);
    }

    /// Take all of `bytes`, or nothing: whether it was taken.
    pub fn take(self: *Budget, bytes: usize) bool {
        return self.takeUpTo(bytes, bytes) == bytes;
    }

    /// A ceiling was given back - a reclaim or an agent's end: the shortage
    /// that asked for it is answered, and full collections stop reclaiming
    /// until the next one. (A young generation that shrinks gives back too, and
    /// an agent what others want, `wanted`, but no more than that: `give` alone.)
    pub fn reclaimed(self: *Budget, bytes: usize) void {
        self.give(bytes);
        self.short.store(false, .monotonic);
    }

    /// Mark the budget short: an ask, an admission or a young generation's
    /// step got less than it wanted.
    pub fn markShort(self: *Budget) void {
        self.short.store(true, .monotonic);
    }

    pub fn isShort(self: *const Budget) bool {
        return self.short.load(.monotonic);
    }

    /// Take `want`, or as much of it as is free if that is `at_least` or
    /// more: what was taken, 0 when refused (a refusal is counted).
    pub fn takeUpTo(self: *Budget, want: usize, at_least: usize) usize {
        return self.takeWithin(want, at_least, false);
    }

    /// `takeUpTo`, letting grants go `overdraftOf` the capacity past it:
    /// an ask's or a young generation's need while nudged agents give back.
    pub fn takeOverdrawn(self: *Budget, want: usize, at_least: usize) usize {
        return self.takeWithin(want, at_least, true);
    }

    fn takeWithin(self: *Budget, want: usize, at_least: usize, overdrawn: bool) usize {
        if (want == 0) return 0;
        var granted = self.granted.load(.monotonic);
        while (true) {
            const own = self.capacity.load(.monotonic);
            const capacity = if (overdrawn) own + overdraftOf(own) else own;
            const free = capacity -| granted;
            const amount = @min(want, free);
            if (amount == 0 or amount < at_least) {
                _ = self.refusals.fetchAdd(1, .monotonic);
                return 0;
            }
            granted = self.granted.cmpxchgWeak(granted, granted + amount, .acq_rel, .monotonic) orelse return amount;
        }
    }

    /// Up to `want` bytes, at least `at_least`, for an agent that the budget has
    /// nothing free for: out of the overdraft, which the others then make good
    /// (`wanted`), and past that out of what they give back, for which the agent
    /// waits, `ns` at most. An eighth of what is wanted is worth taking meanwhile,
    /// less only when the time is over: at a ceiling every ask is V8's last-resort
    /// collection. 0: they gave nothing, and the agent is the asker that the
    /// budget cannot hold.
    pub fn takeOfTheOthers(self: *Budget, want: usize, at_least: usize, others: Others, ns: u64) usize {
        var wait: Wait = .begin(self, want, others, ns);
        defer wait.end();
        while (true) {
            const over = wait.isOver();
            const seen = self.changes.load(.acquire);
            const got = self.takeOverdrawn(want, if (over) at_least else @max(at_least, want / 8));
            if (got != 0 or over) return got;
            wait.forGive(seen);
        }
    }

    /// Give `bytes` back, and wake who waits for them.
    pub fn give(self: *Budget, bytes: usize) void {
        if (bytes == 0) return;
        _ = self.granted.fetchSub(bytes, .acq_rel);
        self.wake();
    }

    /// Whoever waits looks again: something was given, or the host of one that
    /// waits has ended it (`Others.ended`).
    pub fn wake(self: *Budget) void {
        _ = self.changes.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.changes.raw, std.math.maxInt(u32));
    }

    /// Wait until a give after `seen` (`changes` read before), or about
    /// `timeout_ns` (a spurious wake may return sooner).
    pub fn waitForGive(self: *Budget, seen: u32, timeout_ns: u64) void {
        if (self.changes.load(.acquire) != seen) return;
        const timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromNanoseconds(timeout_ns), .clock = .awake } };
        futexIo().futexWaitTimeout(u32, &self.changes.raw, seen, timeout) catch {};
    }
};

/// The agents that a nudge is for: all but the one that waits (`except`; null:
/// that one is not made yet). `nudge` asks each for a collection
/// (protocol_agents.nudgeAgents), and says whether it did.
pub const Others = struct {
    nudge: *const fn (except: ?*ffi.Isolate) bool,
    except: ?*ffi.Isolate,
    /// Whether the agent that waits is ended meanwhile, which its host may do from
    /// any thread: then it waits no longer.
    ended: ?*const std.atomic.Value(bool) = null,
};

/// Someone waits for what the others give back: `ns` from `begin` on. What it
/// misses is wanted of them meanwhile (`Budget.wanted`), and from a tenth of a
/// second after the wait began they are nudged.
pub const Wait = struct {
    budget: *Budget,
    others: Others,
    missing: usize,
    until: u64,
    nudge_at: u64,

    pub fn begin(on: *Budget, missing: usize, others: Others, ns: u64) Wait {
        on.markShort();
        _ = on.missing.fetchAdd(missing, .monotonic);
        const now = platform.monotonicNow().ns;
        return .{ .budget = on, .others = others, .missing = missing, .until = now + ns, .nudge_at = now + between_nudges_ns };
    }

    pub fn end(self: *const Wait) void {
        _ = self.budget.missing.fetchSub(self.missing, .monotonic);
    }

    pub fn isOver(self: *const Wait) bool {
        if (self.others.ended) |ended| if (ended.load(.acquire)) return true;
        return platform.monotonicNow().ns >= self.until;
    }

    /// Until something is given back after `seen` (`changes`, read before the
    /// budget was asked), or the next nudge is due, or the time is over.
    pub fn forGive(self: *Wait, seen: u32) void {
        self.budget.waitForGive(seen, @min(self.nudge_at, self.until) -| platform.monotonicNow().ns);
        if (platform.monotonicNow().ns >= self.nudge_at) self.nudge();
    }

    pub fn nudge(self: *Wait) void {
        self.budget.markShort();
        self.budget.nudge(self.others);
        self.nudge_at = platform.monotonicNow().ns + between_nudges_ns;
    }
};

/// The futex calls' `Io`, as runtime/task_sink.zig's: a futex wait and wake
/// are plain system calls on an address, the same through any Io.Threaded.
fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// The process's budget: V8's one isolate group has one cage.
// process-wide: V8's pointer-compression cage is one per process (one isolate group: V8_COMPRESS_POINTERS_IN_SHARED_CAGE), shared by every Browser's and worker's isolate on every thread; its fields are atomics, a grant one compare-and-swap, and its capacity is written only by the test-build hook below, which a test calls while it alone makes agents.
var budget: Budget = .{ .capacity = .init(production_capacity) };

/// The process's budget.
pub fn process() *Budget {
    return &budget;
}

// The test-build hook (the ruling's): some tests run the budget at a small
// capacity, so they fill it without filling 4 GiB, and with a wait that is only
// a limit to give up at, so that what they see hangs on what the agents do and
// not on how soon a busy machine lets them; they restore both after. Every
// other test, and every build that is not a test, keeps the production
// budget. C symbols, so a test of the Browser - which reaches no adapter
// module - can call them; nothing but a test build has them.
comptime {
    if (builtin.is_test) {
        @export(&testSetCapacity, .{ .name = "crane_test_set_cage_budget_capacity" });
        @export(&testSetWait, .{ .name = "crane_test_set_cage_budget_wait" });
        @export(&testGranted, .{ .name = "crane_test_cage_budget_granted" });
        @export(&testIdleAdmission, .{ .name = "crane_test_cage_budget_idle_admission" });
        @export(&testAsks, .{ .name = "crane_test_cage_budget_asks" });
        @export(&testNudges, .{ .name = "crane_test_cage_budget_nudges" });
        @export(&testEndingChecks, .{ .name = "crane_test_cage_budget_ending_checks" });
        @export(&testEndingNudgeable, .{ .name = "crane_test_cage_budget_ending_nudgeable" });
    }
}

/// Set the budget's capacity; the one it had. 0: the production capacity.
fn testSetCapacity(bytes: usize) callconv(.c) usize {
    return budget.capacity.swap(if (bytes == 0) production_capacity else bytes, .acq_rel);
}

/// Set how long who needs more waits for the others; the time it was. 0: the
/// production one.
fn testSetWait(ns: u64) callconv(.c) u64 {
    return budget.wait_ns.swap(if (ns == 0) production_wait_ns else ns, .acq_rel);
}

/// What is granted now.
fn testGranted() callconv(.c) usize {
    return budget.grantedBytes();
}

/// Asks at a ceiling so far, process-wide.
fn testAsks() callconv(.c) usize {
    return budget.asks.load(.monotonic);
}

/// Nudges sent so far, process-wide.
fn testNudges() callconv(.c) usize {
    return budget.nudges.load(.monotonic);
}

/// Agents checked in the middle of their end so far.
fn testEndingChecks() callconv(.c) usize {
    return budget.ending_checks.load(.monotonic);
}

/// Of those, how many a nudge would have reached (0: every one skipped).
fn testEndingNudgeable() callconv(.c) usize {
    return budget.ending_nudgeable.load(.monotonic);
}

/// How many idle agents the PRODUCTION budget holds, with this build's
/// young generation.
fn testIdleAdmission() callconv(.c) usize {
    return idleAdmission(production_capacity, buildMaxYoung());
}

test "an agent starts at its share of what is free - the first at V8's own ceiling, later ones an eighth - never past its own limit or under the floor" {
    try std.testing.expectEqual(v8_default_old_bytes, startOld(v8_default_old_bytes, 0, production_capacity));
    try std.testing.expectEqual((production_capacity - 1406 * mib) / 8, startOld(v8_default_old_bytes, 1406 * mib, production_capacity));
    try std.testing.expectEqual(floor_old_bytes, startOld(v8_default_old_bytes, production_capacity - 4 * mib, production_capacity));
    try std.testing.expectEqual(@as(usize, 48 * mib), startOld(48 * mib, 0, production_capacity));
    // An ask: twice the ceiling, or its share of what is free when that is
    // more.
    try std.testing.expectEqual(@as(usize, 200 * mib), raiseTarget(100 * mib, v8_default_old_bytes, production_capacity - 100 * mib, production_capacity));
    try std.testing.expectEqual(v8_default_old_bytes, raiseTarget(100 * mib, v8_default_old_bytes, 0, production_capacity));
    try std.testing.expectEqual(@as(usize, 48 * mib), raiseTarget(48 * mib, 48 * mib, 0, production_capacity));
}

test "an agent has to spare what its ceiling has above twice its heap, above its pages and above the floor" {
    try std.testing.expectEqual(@as(usize, 80 * mib), spareOld(100 * mib, 10 * mib, 15 * mib, v8_default_old_bytes, .twice));
    try std.testing.expectEqual(@as(usize, 60 * mib), spareOld(100 * mib, 10 * mib, 40 * mib, v8_default_old_bytes, .twice));
    try std.testing.expectEqual(@as(usize, 94 * mib), spareOld(100 * mib, 0, 0, v8_default_old_bytes, .twice));
    try std.testing.expectEqual(@as(usize, 0), spareOld(100 * mib, 60 * mib, 70 * mib, v8_default_old_bytes, .twice));
    try std.testing.expectEqual(@as(usize, 25 * mib), spareOld(100 * mib, 60 * mib, 70 * mib, v8_default_old_bytes, .least));
    try std.testing.expectEqual(@as(usize, 0), spareOld(2 * mib, 0, 0, 2 * mib, .least));
}

test "how large a young generation may grow: the build's while sixteen agents could have as much of what is free, then half and half again, never under 24 MiB" {
    try std.testing.expectEqual(@as(usize, 96 * mib), youngMaxAt(96 * mib, 1536 * mib));
    try std.testing.expectEqual(@as(usize, 48 * mib), youngMaxAt(96 * mib, 1535 * mib));
    try std.testing.expectEqual(@as(usize, 24 * mib), youngMaxAt(96 * mib, 700 * mib));
    try std.testing.expectEqual(@as(usize, 24 * mib), youngMaxAt(96 * mib, 0));
    // The default, and a build that says less, are what they are.
    try std.testing.expectEqual(@as(usize, 24 * mib), youngMaxAt(24 * mib, 0));
    try std.testing.expectEqual(@as(usize, 6 * mib), youngMaxAt(6 * mib, 0));
}

test "what is wanted back is what agents wait for and what is granted past the capacity" {
    var some: Budget = .{ .capacity = .init(100 * mib) };
    try std.testing.expect(some.take(100 * mib));
    try std.testing.expectEqual(@as(usize, 0), some.wanted());
    try std.testing.expectEqual(@as(usize, 3 * mib), some.takeOverdrawn(3 * mib, 3 * mib));
    try std.testing.expectEqual(@as(usize, 3 * mib), some.wanted());
    _ = some.missing.fetchAdd(5 * mib, .monotonic);
    try std.testing.expectEqual(@as(usize, 8 * mib), some.wanted());
    some.give(50 * mib);
    try std.testing.expectEqual(@as(usize, 5 * mib), some.wanted());
}

test "a reclaim lowers a ceiling over eight times the live heap to four times it, never under the floor" {
    try std.testing.expectEqual(@as(?usize, 40 * mib), reclaimTarget(1400 * mib, 10 * mib, v8_default_old_bytes));
    try std.testing.expectEqual(@as(?usize, null), reclaimTarget(80 * mib, 10 * mib, v8_default_old_bytes));
    try std.testing.expectEqual(@as(?usize, floor_old_bytes), reclaimTarget(1400 * mib, 1 * mib, v8_default_old_bytes));
    try std.testing.expectEqual(@as(?usize, null), reclaimTarget(floor_old_bytes, 0, v8_default_old_bytes));
}

test "a shortage is answered by the next ceiling given back, not by a young generation that shrinks" {
    var b: Budget = .{ .capacity = .init(100 * mib) };
    try std.testing.expect(b.take(90 * mib));
    try std.testing.expectEqual(@as(usize, 0), b.takeUpTo(20 * mib, 20 * mib));
    b.markShort();
    try std.testing.expect(b.isShort());
    b.give(2 * mib);
    try std.testing.expect(b.isShort());
    b.reclaimed(30 * mib);
    try std.testing.expect(!b.isShort());
    try std.testing.expectEqual(@as(usize, 58 * mib), b.grantedBytes());
}

test "only an overdrawn take goes past the capacity, by a 32nd of it" {
    var b: Budget = .{ .capacity = .init(320 * mib) };
    try std.testing.expect(b.take(320 * mib));
    try std.testing.expectEqual(@as(usize, 0), b.takeUpTo(1 * mib, 1 * mib));
    try std.testing.expectEqual(@as(usize, 10 * mib), b.takeOverdrawn(20 * mib, 1 * mib));
    try std.testing.expectEqual(@as(usize, 0), b.takeOverdrawn(1 * mib, 1 * mib));
}

test "the production budget holds 202 idle agents" {
    try std.testing.expectEqual(@as(usize, 202), idleAdmission(production_capacity, buildMaxYoung()));
}

fn nudgeNobody(_: ?*ffi.Isolate) bool {
    return true;
}

test "who finds nothing free takes of the overdraft at once, without a nudge; past that it waits, and what is given meanwhile is its" {
    const others: Others = .{ .nudge = nudgeNobody, .except = null };
    var some: Budget = .{ .capacity = .init(320 * mib) };
    try std.testing.expect(some.take(320 * mib));
    // The overdraft is a 32nd: 10 MiB.
    try std.testing.expectEqual(@as(usize, 6 * mib), some.takeOfTheOthers(6 * mib, 6 * mib, others, 0));
    try std.testing.expect(some.isShort());
    try std.testing.expectEqual(@as(usize, 0), some.nudges.load(.monotonic));
    // 4 MiB are left of it: too little for a young generation's step of 6, enough for an ask that would have 64.
    try std.testing.expectEqual(@as(usize, 0), some.takeOfTheOthers(6 * mib, 6 * mib, others, 0));
    try std.testing.expectEqual(@as(usize, 326 * mib), some.grantedBytes());
    try std.testing.expectEqual(@as(usize, 4 * mib), some.takeOfTheOthers(64 * mib, 4 * mib, others, 0));
    // Another agent gives when this one waits, and what is wanted: these 12 MiB and the overdraft's 10.
    const Giver = struct {
        fn run(of: *Budget) void {
            while (of.missing.load(.monotonic) == 0) std.Thread.yield() catch {};
            of.give(of.wanted());
        }
    };
    const thread = try std.Thread.spawn(.{}, Giver.run, .{&some});
    try std.testing.expectEqual(@as(usize, 12 * mib), some.takeOfTheOthers(12 * mib, 12 * mib, others, 60 * std.time.ns_per_s));
    thread.join();
    try std.testing.expectEqual(@as(usize, 0), some.missing.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 320 * mib), some.grantedBytes());
}

test "who waits in vain has nudged the others, and gets nothing when the time is over" {
    var some: Budget = .{ .capacity = .init(32 * mib) };
    try std.testing.expect(some.take(33 * mib) == false);
    try std.testing.expect(some.take(32 * mib));
    const others: Others = .{ .nudge = nudgeNobody, .except = null };
    try std.testing.expectEqual(@as(usize, 0), some.takeOfTheOthers(6 * mib, 6 * mib, others, 2 * between_nudges_ns));
    try std.testing.expect(some.nudges.load(.monotonic) >= 1);
    try std.testing.expectEqual(@as(usize, 32 * mib), some.grantedBytes());
    // One whose host has ended it does not wait, however long it may.
    const ended: std.atomic.Value(bool) = .init(true);
    const nudged = some.nudges.load(.monotonic);
    try std.testing.expectEqual(@as(usize, 0), some.takeOfTheOthers(6 * mib, 6 * mib, .{ .nudge = nudgeNobody, .except = null, .ended = &ended }, std.time.ns_per_hour));
    try std.testing.expectEqual(nudged, some.nudges.load(.monotonic));
    // One nudge is for all who wait then: a second one right after it is not sent.
    some.nudged_at.store(0, .monotonic);
    const sent = some.nudges.load(.monotonic);
    some.nudge(others);
    some.nudge(others);
    try std.testing.expectEqual(sent + 1, some.nudges.load(.monotonic));
}
