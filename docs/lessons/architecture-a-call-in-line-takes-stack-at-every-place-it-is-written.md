# Architecture: A call that is in line takes stack at every place it is written

**Date**: 2026-12-23
**Lesson**: An `inline fn` puts its variables into the frame of every function that names it, once for each place, used on that path or not. A frame that script can nest - an event dispatch, a callback, a getter - pays for all of them at each level, and V8 gives a thread 984 KB for all levels together.

**Why**: In a release LLVM shares the places of variables that do not live at the same time, but not those that are live across the nested call, and it keeps the spill slots of every copy. In a Debug build every variable has a place of its own. Instruction counts show none of this: the change that put the calls in line saved instructions in every row.

**What Happened**: The call from a dispatch down to V8 was put in line in the source (GitHub #650). An event handler has three kinds of call (an ordinary one, `error` on a global, `beforeunload`), and the frame of `processEventHandler` held all three. An `onclick` that sends its own event went 57 levels deep in a release where it had gone 86; in a Debug program the frame was 27 KB, and tests/html/gs2_history_nesting_per_history_test.zig came to 12 of the 16 levels it needs. With one kind left in the frame it was still 19.7 KB: that one call wrote the body of `invokeDirect` three more times, for paths a nested event does not take.

**Fix**:
1. The kinds that are rare are `noinline` functions of their own (EventTarget.zig `processErrorHandler`, `processBeforeUnloadHandler`): the frame that nests holds one copy, in every build.
2. A body that must be in line in a release and is written more than once is called with a modifier that depends on the build: `const in_line_in_a_release: std.builtin.CallModifier = if (builtin.mode == .debug) .never_inline else .always_inline;` and `@call(in_line_in_a_release, body, .{...})` (protocol_callbacks.zig `invokeDirect`).
3. tests/html/str652_nested_dispatch_depth_test.zig counts how many levels deep a listener and a handler go.

**Takeaway**: **When you put a call in line on a path that script can nest, count the stack of a level, not only the instructions: list the frames between two levels in a debugger (`GetCFA` of each frame) and look for copies that the nested path does not use.**
