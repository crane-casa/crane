//! How far V8 lets a heap grow between two full collections: a V8 BUILD
//! option, `-Dv8-heap-growth-ceiling` (declared by engine_build.zig).
//!
//! A full collection ends with a limit: the size at which V8 collects the
//! whole heap the next time. V8 16.0 has a new rule for it (16.0.141.32
//! src/heap/heap-controller.cc:39-64 ComputeSqrtLimit):
//!
//!     limit = lives + 80 * sqrt(allocation speed * lives)
//!
//! in bytes and bytes a millisecond, no less than 1.1 times what lives and no
//! more than 4 times; and 8 MB and the young generation above it at the least
//! (BoundAllocationLimit). The root is a paper's: M. Kirisame, P. Shenoy, P.
//! Panchekha, "Optimal Heap Limits for Reducing Browser Memory Use", OOPSLA
//! 2022, https://arxiv.org/abs/2204.10455. Of all rules it has the heaps that
//! share a memory hold the least for the time that their collections take.
//! What a second is worth in memory it leaves to whoever ships: that is the 80,
//! and for a page that makes much at a time the 4, which it comes to at once.
//!
//! V8 15.7 multiplied what lives by a factor of the two speeds, whose most came
//! from how large the heap may ever be (heap-controller.cc MaxGrowingFactor):
//! 1.75 for the 1,400 MB of a process's first agent, 1.3 for the 300 that a
//! later one begins with (memory_limit.zig), and 4 from 2 GB on. In 16.0 it is
//! 4 for every heap. So a page that keeps much of what it makes held twice the
//! memory.
//!
//!     zig build ... -Dv8-heap-growth-ceiling=<percent>
//!
//!   | -Dv8-heap-growth-ceiling | V8 is started with              | what it is                 |
//!   |--------------------------|---------------------------------|----------------------------|
//!   | not given                | the flag of `default_ceiling`   | THE DEFAULT: 200           |
//!   | n (110 and up)           | --sqrt-allocation-limits-max-   | at most n percent of what  |
//!   |                          | growing-factor=n/100            | lives; 400 is V8's own     |
//!
//! WHY THE CEILING AND NOT THE 80. With 6 to 10 in its place a busy page of 30
//! MB held what it held on 15.7, and one of 150 MB collected every 20 MB: the
//! root leaves a large heap less room for its size than a small one, and at a
//! small factor nearly none. A ceiling is for each the same part of itself.
//! And a factor's memory depends on how fast the machine is just then; a
//! ceiling's does not.
//!
//! Why a build option of this adapter and no option of the engine protocol: it
//! is one engine's collector, and V8 reads its flags once, when it starts, for
//! the whole process (as young_generation.zig and memory_pool.zig say of
//! theirs). ResourceConstraints, the call that has the young generation's size,
//! knows a first and a last limit and nothing of the steps between them.

const std = @import("std");
/// The adapter's own build options: declared by engine_build.zig, in an
/// options module only the engine adapter's module imports.
const adapter_options = @import("adapter_options");

/// THE DEFAULT, for a build that does not say: percent of what lives; null is
/// V8's own, 400. ONE constant, so the choice is one line ([ruling
/// node650-93]).
pub const default_ceiling: ?u16 = 200;

/// What this build was given: `-Dv8-heap-growth-ceiling` (null: not given).
pub const requested_ceiling: ?u16 = adapter_options.heap_growth_ceiling;

/// What this build adds to the flags V8 starts with - at run time and at
/// snapshot generation alike (snapshot_loader.zig `RUNTIME_V8_FLAGS`): empty,
/// or one flag led by the space that joins it to the set.
pub const flag: []const u8 = flagFor(requested_ceiling orelse default_ceiling);

/// V8's least: what sqrt_allocation_limits_min_growing_factor says, 1.1. V8
/// takes the ceiling between that and nothing else (std::clamp), so a lower
/// one means nothing.
const least = 110;

/// The flag of a ceiling of `percent`, as V8 16.0.141.32 spells it
/// (src/flags/flag-definitions.h:2802-2804: a float).
pub fn flagFor(comptime percent: ?u16) []const u8 {
    const n = percent orelse return "";
    if (n < least) @compileError(std.fmt.comptimePrint("-Dv8-heap-growth-ceiling={d}: V8 lets a heap grow to {d} percent of what lives at the least", .{ n, least }));
    return std.fmt.comptimePrint(" --sqrt-allocation-limits-max-growing-factor={d}.{d:0>2}", .{ n / 100, n % 100 });
}
