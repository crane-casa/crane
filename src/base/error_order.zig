//! Which values Crane's errors have. An error is a number in the code, and the compiler gives the
//! numbers out in the order in which it first needs one for a name. So one new error in the middle gave
//! all behind it other numbers, and the functions that return or compare them other code: a release
//! had to be made again in all of its parts for it, and a counted profile lost the functions whose names
//! are made of their code (GitHub #2201, #1892).
//!
//! Here every name of error_names.zig gets its number before the compiler looks at any code: the first
//! thing that Zig's start asks of a program is the type of its `main` (lib/std/start.zig). A name that
//! is not in the list gets a number behind them.

const names = @import("error_names.zig").names;

/// The type of what `main` is given. `tools/error_order.zig` holds each program's root file to it.
pub fn Before(comptime Given: type) type {
    comptime {
        @setEvalBranchQuota(1_000_000);
        for (@typeInfo(names).error_set.error_names.?) |name| _ = @intFromError(@field(anyerror, name));
    }
    return Given;
}
