//! The blocks that dead nodes' listeners were in, for the next nodes' (GitHub #947).
//!
//! A page that makes an element, listens to it and drops it gives the heap a block for each, and asks it for one like it for the
//! next. Birth, free and the passage through the quarantine, with what the heap makes sure of on the way, were 500 of the 3,460
//! instructions of such an element. Here the block stays with the Browser, as the element's own stays with its document
//! (dom.prepared_elements), by the same rules (runtime.DeadBlocks): up to as many as the page asked for since the last such safe
//! point, freed to anyone who still names one, never issued while it is one of the newest, and never as anything but the first
//! block of a node's event listener list.
//!
//! That is the block with room for one listener, which is all that most targets have: one that grew goes to the heap.
//!
//! FREED TWICE. A block has no stamp that says it is freed, as a node has. But one that waits reads as a freed block does, and
//! its header that it has room for no listener: whoever would free it again gives the heap a size that is no such block's, which
//! the heap names (`List.deinit`, heap.Engine.freeSatellite).
//!
//! On the window agent's thread, where nodes are made and end.

const std = @import("std");
const runtime = @import("runtime");
const instance_bridge = @import("instance_bridge.zig");
const event_listener_list = @import("event_listener_list.zig");

const Block = *align(16) [runtime.DeadBlocks.bytes]u8;

comptime {
    // A slot of the heap's class for it, whole.
    if (std.mem.alignForward(usize, event_listener_list.first_block_bytes, 16) != runtime.DeadBlocks.bytes) @compileError("the block of one listener is not of the size that runtime.DeadBlocks keeps");
}

/// A Browser's: a field of its bridge (dom.instance_bridge).
pub const Blocks = struct {
    /// Made with the first listener of its nodes.
    dead: ?runtime.DeadBlocks = null,

    /// The Browser ends, and its heap after this.
    pub fn deinit(self: *Blocks) void {
        if (self.dead) |*dead| dead.letGo();
        self.* = undefined;
    }
};

inline fn bridgeOf(scope: *runtime.BrowserScope) ?*instance_bridge.Bridge {
    return scope.existingTable(.node_bases, instance_bridge.Bridge);
}

noinline fn begin(bridge: *instance_bridge.Bridge, scope: *runtime.BrowserScope) *runtime.DeadBlocks {
    bridge.listener_blocks.dead = .init(scope.allocator, &scope.slab, {});
    const dead = &bridge.listener_blocks.dead.?;
    dead.busy = &bridge.dead.blocks;
    return dead;
}

/// The block of a node's first listener, zero, for `scope`'s Browser; null when none waits, and the caller asks the heap. Every
/// first block is asked for here: it is how it is known how many the page makes.
pub inline fn take(scope: *runtime.BrowserScope) ?[]align(16) u8 {
    const bridge = bridgeOf(scope) orelse return null;
    const dead = if (bridge.listener_blocks.dead) |*made| made else begin(bridge, scope);
    return dead.take(void) orelse return null;
}

/// `block`, a dead node's first, whose listener is gone, stays for the next one; false when it has to go back to the heap.
pub inline fn keep(scope: *runtime.BrowserScope, block: []align(8) u8) bool {
    const bridge = bridgeOf(scope) orelse return false;
    if (bridge.listener_blocks.dead) |*dead| return dead.keep(@as(Block, @ptrCast(@alignCast(block.ptr))));
    return false;
}

/// How many wait, for tests and reports.
pub fn resting(scope: *runtime.BrowserScope) usize {
    const bridge = bridgeOf(scope) orelse return 0;
    return if (bridge.listener_blocks.dead) |*dead| dead.waiting() else 0;
}

// Tests: tests/html/evt657_r41_listener_blocks_test.zig.
