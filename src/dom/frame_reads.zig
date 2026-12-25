//! What one read asks of the frames around a document (GitHub #1373).
//!
//! The window of a frame is as large as its container's box (Window `childViewport`), and nothing in it is rendered where its container is not
//! (dom.style.engine `frameRendered`). For either answer the document around it has its styles and its layout made, which ask the same two things of its own
//! window.
const std = @import("std");
const runtime = @import("runtime");

/// The reads of the windows of one Browser, on their thread.
pub const Reads = struct {
    pub const scope_slot: runtime.BrowserScope.Slot = .frame_reads;

    /// How often a container was asked for the size of its frame's window (tests).
    containers: u64 = 0,

    pub fn init(_: std.mem.Allocator) Reads {
        return .{};
    }

    pub fn deinit(_: *Reads) void {}
};

/// The container of `window`, a frame's, is asked for the size of that.
pub fn containerAsked(window: *const runtime.Instance) void {
    (runtime.BrowserScope.ofInstance(window).of(Reads) catch return).containers += 1;
}
