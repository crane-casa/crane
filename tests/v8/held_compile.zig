//! A compile of V8's that is held at a point on its own thread: brought for certain (GitHub #2645).
//!
//! V8's compilers come one after the other: what the first has made is used as the function runs again, and only as it runs does the function get hot for
//! the next. Where other work of the machine has V8's threads, the first is done when a loop of a fixed number of calls is over: then nobody asks for the
//! second, and a test that waits for it waits for nothing. So the function runs until the compile is there.
const give_up = @import("give_up");
const ffi = @import("v8").ffi;

/// A function that V8 compiles on its threads, and calls enough to have it do so where they have nothing else to do.
pub const hot = "globalThis.hot = (n) => { let s = 0; for (let i = 0; i < n; i++) s = (s + i * 3) | 0; return s; }; " ++ run;
/// More calls of the page's `hot`.
pub const run = "for (let k = 0; k < 20000; k++) hot(1000); 'ran'";

/// Waits until a thread of V8's is held at `point`, which is armed (ffi.v8_test_CompileSyncPoint_BlockAt); `page` has run `hot`, and runs it again meanwhile:
/// `page.expect(expected, source)`.
pub fn untilHeld(point: [*:0]const u8, page: anytype) !void {
    const waiting: give_up.Deadline = .default();
    while (!ffi.v8_test_CompileSyncPoint_WaitUntilBlocked(point, 50)) {
        if (!waiting.on("a compile on a thread of its own")) return error.V8CompilesNothing;
        try page.expect("ran", run);
    }
}
