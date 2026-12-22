//! A pool of one agent's records of one kind, taken from its heap a block at a
//! time (lane evt657 round 6, GitHub #658).
//!
//! A record that is made and freed once an operation - a queued microtask's -
//! costs some 1,000 instructions in the agent's heap, which checks and clears
//! memory both ways. Eight were kept back for that, so a chain of microtasks
//! never reached the heap, and a page that queued a hundred at once paid it
//! for each: a quarter of the whole microtask.
//!
//! The shape is the wrapper cache's (wrapper_cache.zig `Chunk`) and the slab
//! allocator's (Bonwick, "The Slab Allocator", USENIX Summer 1994, section
//! 3.2): blocks of equal objects, each with its own free ones, a list of the
//! blocks that still have room, and an empty block given back to the heap -
//! but for the last, so that one record at a time makes no traffic. Blink
//! gets the same from PartitionAlloc's buckets, WebKit from its FastMalloc.
//!
//! On the agent's thread only.

const std = @import("std");
const invariant = @import("invariant");

/// Records of type `Record`, `per_block` to a block, each as its fields'
/// defaults make it until it is first taken. A record comes back out as it was
/// given back: what its next taker does not set, its last one leaves as the
/// defaults have it.
///
/// The defaults are read where a block is made and nowhere else: a record's
/// may point at functions of the engine, and a program that only names the
/// pool's type - an agent's record has one - need not link them (html_core's
/// own tests).
pub fn RecordPool(comptime Record: type, comptime per_block: comptime_int) type {
    return struct {
        const Pool = @This();

        /// Every block, and the ones with a free record, the one last given
        /// back to first.
        blocks: std.DoublyLinkedList = .{},
        with_room: std.DoublyLinkedList = .{},

        const Slot = struct {
            record: Record,
            block: *Block,
            next_free: ?*Slot = null,
        };

        const Block = struct {
            /// Null once the pool ended: the last record given back frees the
            /// block then.
            pool: ?*Pool,
            allocator: std.mem.Allocator,
            in_blocks: std.DoublyLinkedList.Node = .{},
            /// On `with_room` exactly while `free` is not null.
            in_with_room: std.DoublyLinkedList.Node = .{},
            free: ?*Slot = null,
            in_use: u32 = 0,
            slots: [per_block]Slot,
        };

        /// A record, the caller's until `give`. `allocator`: the agent's.
        pub fn take(self: *Pool, allocator: std.mem.Allocator) error{OutOfMemory}!*Record {
            const block: *Block = if (self.with_room.first) |first|
                @alignCast(@fieldParentPtr("in_with_room", first))
            else
                try self.addBlock(allocator);
            const slot = block.free.?;
            block.free = slot.next_free;
            block.in_use += 1;
            if (block.free == null) self.with_room.remove(&block.in_with_room);
            return &slot.record;
        }

        fn addBlock(self: *Pool, allocator: std.mem.Allocator) error{OutOfMemory}!*Block {
            const block = try allocator.create(Block);
            block.* = .{ .pool = self, .allocator = allocator, .slots = undefined };
            for (&block.slots) |*slot| {
                slot.* = .{ .record = .{}, .block = block, .next_free = block.free };
                block.free = slot;
            }
            self.blocks.append(&block.in_blocks);
            self.with_room.prepend(&block.in_with_room);
            return block;
        }

        /// `record`, one that `take` gave, back. Nothing of it is read after.
        pub fn give(record: *Record) void {
            const slot: *Slot = @alignCast(@fieldParentPtr("record", record));
            const block = slot.block;
            invariant.assert(block.in_use != 0, @src());
            const was_full = block.free == null;
            slot.next_free = block.free;
            block.free = slot;
            block.in_use -= 1;
            const pool = block.pool orelse {
                if (block.in_use == 0) block.allocator.destroy(block);
                return;
            };
            if (was_full) pool.with_room.prepend(&block.in_with_room);
            // An empty block goes, while another has room.
            if (block.in_use == 0 and pool.with_room.first != pool.with_room.last) pool.destroyBlock(block);
        }

        fn destroyBlock(self: *Pool, block: *Block) void {
            self.with_room.remove(&block.in_with_room);
            self.blocks.remove(&block.in_blocks);
            block.allocator.destroy(block);
        }

        /// The agent ends, and the pool with it: its memory may go after. A
        /// record still in use stays its taker's until `give`.
        pub fn end(self: *Pool) void {
            while (self.blocks.popFirst()) |link| {
                const block: *Block = @alignCast(@fieldParentPtr("in_blocks", link));
                block.pool = null;
                if (block.in_use == 0) block.allocator.destroy(block);
            }
            self.with_room = .{};
        }
    };
}
