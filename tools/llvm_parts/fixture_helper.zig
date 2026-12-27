//! A module of the program of `check-llvm-parts` with flags of its own (build.zig).

var calls: u64 = 0;

pub noinline fn count(x: u64) u64 {
    calls += 1;
    return x +% calls;
}
