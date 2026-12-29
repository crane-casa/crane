# Architecture: The first caller pays for what the compiler evaluates once

**Date**: 2026-12-29
**Lesson**: A function that the compiler evaluates once and keeps needs its own `@setEvalBranchQuota`, for its first caller pays, and which one that is differs from build to build.

**Why**: `comptime f(T)` is evaluated once for each `T`. The loops in it are counted against the allowance (1,000 unless somebody says more) of the function in which the compiler meets it first, together with all that this function evaluates itself. The order in which the compiler meets functions is another one for each program, target and mode.

**What Happened**: `faultOf` (src/runtime/instance.zig, GitHub #2043) compares each level of a State's ancestry with those before it. Every build that the landing makes compiled. `zig build crane -Doptimize=ReleaseSafe` on macOS did not: "evaluation exceeded 1000 backwards branches", eight times, from readers of `stateAs` that have nothing to do with it (accessibility_tree.zig, forms/options.zig), and from `same_object_cache.end`, which reads the names of fields letter by letter.

**Fix**: `@setEvalBranchQuota(100_000)` as the first statement of the `comptime` block of the function that is kept, and of the one that calls it: the call itself is counted too, before the callee can ask for more.

**Takeaway**: **A comptime function that loops says its own allowance, and so does whoever wraps it. That a build passes says nothing for the next program.**
