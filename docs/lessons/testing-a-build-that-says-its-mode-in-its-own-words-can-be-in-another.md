# Testing: A build that says its mode in its own words can be in another - ask a module of it

**Date**: 2026-12-23
**Lesson**: A line that tells how a program was built is read from the program (`builtin.mode` in one of its modules), and the build's configuration checks every module against it. The words the build was given are a wish.

**Why**: In Zig's build system a module that names no mode takes its root module's. Nothing says so, nothing fails, and the program differs only in the checks that never run.

**What Happened**: GitHub #940: the bug-finding WPT runner printed "Crane modules Debug" from the day it was made. 1,393 of its 1,395 Crane modules were ReleaseSafe, because the graph's configuration held the mode and only two modules named it. So no check that Crane makes in Debug alone had ever run in WPT. node650 found it by looking for the text of such a check in the binary. With the modules in Debug the first run of the whole worklist ended 12 files in two checks, both real.

**Fix**: build.zig gives the runner's own graph its mode in one walk over all its modules, the impls included. `checkCraneModules` (tests/wpt_runner/build_mode.zig) fails the configuration of any checked build with a module in another mode. The runner prints `runtime.compiled_mode` and does not compile if that differs from what the build says.

**Takeaway**: **A check that never runs looks like a check that passes: look for its text in the binary, or let the binary say which checks it holds.**
