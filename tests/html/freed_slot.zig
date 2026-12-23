//! The slot of an Instance a test has just freed, made the next one its heap issues: for a case
//! about the object that takes a freed one's address (lane parse2, GitHub #735).
//!
//! A bucket issues the free slots of the word it has claimed (runtime/heap/root.zig `Claim`), then
//! claims the next: the lowest free ones of its spans, in turn. So a slot freed now comes after
//! every free slot the bucket reaches before it, and how many those are is the business of
//! whatever ran in the scope before - the process's standalone one serves every test of the
//! process. A test that only gave the claim back got the freed slot in a process of its own, and
//! another one after other tests (train 5's test-verify on macOS, 2026-12-22).
//!
//! Its twin for the engine adapter's tests: tests/v8/freed_slot.zig (a test root imports no file outside its
//! directory).

const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");

/// The slots taken so that a freed one is next. The test makes its object, then releases them.
pub const Next = struct {
    slab: *runtime.SlabAllocator,
    fillers: std.ArrayList(*runtime.Instance) = .empty,

    /// Let the taken slots go.
    pub fn release(self: *Next) void {
        for (self.fillers.items) |filler| self.slab.free(filler);
        self.fillers.deinit(std.heap.page_allocator);
        self.* = undefined;
    }
};

/// Take every slot `scope`'s heap issues before the one `freed` had - an Instance of the scope, no
/// node, freed - and leave that one free, the next it issues. `error.SlotNotFree` when it never comes:
/// the freed Instance's slot did not go back. (A node's Instance is in its node's one block:
/// `nextNode`.)
pub fn next(scope: *runtime.BrowserScope, freed: *const runtime.Instance) !Next {
    const heap = try scope.heapEngine();
    heap.returnClaims();
    var taken: Next = .{ .slab = &scope.slab };
    errdefer taken.release();
    // With no claim out, every slot of the open spans is live or free: once
    // that many are taken, none that was free now is left. (The counts have the nodes' blocks too.)
    const slots = heap.instanceCounts();
    for (0..slots.capacity - slots.live) |_| {
        const filler = try taken.slab.alloc(&filler_vtable);
        if (filler == freed) {
            // Free again, and lower than any other the bucket has left.
            taken.slab.free(filler);
            heap.returnClaims();
            return taken;
        }
        taken.fillers.append(std.heap.page_allocator, filler) catch |err| {
            taken.slab.free(filler);
            return err;
        };
    }
    return error.SlotNotFree;
}

const filler_methods: u8 = 0;
/// A slot and nothing else: never torn down, its slot handed back.
const filler_vtable: runtime.VTable = .{ .name = "SlotFiller", .deinit = null, .methods_ptr = &filler_methods };

/// The nodes made so that a freed one's block is next. The test makes its node, then releases them.
pub const NextNode = struct {
    fillers: std.ArrayList(*runtime.Instance) = .empty,

    /// Let them go.
    pub fn release(self: *NextNode) void {
        for (self.fillers.items) |filler| dom.node_creation.destroyUninserted(filler);
        self.fillers.deinit(std.heap.page_allocator);
        self.* = undefined;
    }
};

/// `next` for a node. A node is one block (heap.node_head_bytes), which a node of its own bucket alone
/// can have next - one of its type: so the test makes the nodes that take the blocks before it,
/// `make(context)` one of the freed node's type, never inserted.
pub fn nextNode(scope: *runtime.BrowserScope, freed: *const runtime.Instance, context: anytype, comptime make: fn (@TypeOf(context)) anyerror!*runtime.Instance) !NextNode {
    const heap = try scope.heapEngine();
    heap.returnClaims();
    var taken: NextNode = .{};
    errdefer taken.release();
    // As in `next`: a bucket has no more free blocks than all of them have.
    const blocks = heap.instanceCounts();
    for (0..blocks.capacity - blocks.live) |_| {
        const filler = try make(context);
        if (filler == freed) {
            dom.node_creation.destroyUninserted(filler);
            heap.returnClaims();
            return taken;
        }
        taken.fillers.append(std.heap.page_allocator, filler) catch |err| {
            dom.node_creation.destroyUninserted(filler);
            return err;
        };
    }
    return error.SlotNotFree;
}
