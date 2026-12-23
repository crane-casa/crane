//! The interfaces of a realm whose wrapper is a copy of the realm's prepared object of it (GitHub #650): from an
//! interface's vtable to that object, for the wraps that take one entry into V8 (plain_node_wrap.zig, plain_object_wrap.zig).
//!
//! A table is a field of its realm's WrapperCache, used on its agent's thread, and OPEN - `isolate` is set - only while
//! the realm is attached and in its agent's map: so an object of a realm that has ended, is detached or belongs to another
//! agent finds none, and one test says so.
//!
//! The prepared object is the context's, in its embedder data; the handle here is weak, so it keeps no realm alive - and
//! never empty while the table is open, because an attached realm's context is held strongly.

const std = @import("std");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");

/// `Facts`: what an interface's wraps need to know beside the object.
pub fn PreparedTable(comptime Facts: type) type {
    return struct {
        const Self = @This();

        /// The realm's agent's isolate while the table may be asked; null before the first interface is learned, and from
        /// `close` on.
        isolate: ?*ffi.Isolate = null,
        /// Open addressing by the interface's key, a power of two of them, at most half used, none ever taken out. OWNED:
        /// the realm's allocator's.
        entries: [*]Entry = undefined,
        /// One less than how many there are; 0 for none.
        mask: u32 = 0,
        count: u32 = 0,

        pub const Entry = struct {
            vtable: ?*const runtime.VTable,
            /// The realm's prepared object of the interface, by a weak handle (v8_Context_PreparedObject). OWNED.
            prepared: *ffi.Object,
            facts: Facts,
        };

        const first_capacity = 16;

        /// An interface's place: a number of its name's, the same in every build (GitHub #865). By the vtable's address it was
        /// where the linker had put it, and two common interfaces with one place cost each wrapper of the second a look more. This
        /// multiplier keeps the commonest node interfaces apart, as many as a table of each size takes (a test below names them).
        inline fn placeOf(vtable: *const runtime.VTable, mask: u32) usize {
            return ((vtable.interface_key *% 0x51BC758F) >> 16) & mask;
        }

        fn all(self: *const Self) []Entry {
            return if (self.mask == 0) &.{} else self.entries[0 .. self.mask + 1];
        }

        /// What is known of the interface whose vtable is `vtable`, or null. Only of an open table, which has an entry.
        pub inline fn find(self: *const Self, vtable: *const runtime.VTable) ?*const Entry {
            const at = placeOf(vtable, self.mask);
            const entry = &self.entries[at];
            return if (entry.vtable == vtable) entry else self.findPast(vtable, at);
        }

        /// Another interface has its place.
        noinline fn findPast(self: *const Self, vtable: *const runtime.VTable, place_of: usize) ?*const Entry {
            var at = place_of;
            while (self.entries[at].vtable != null) {
                at = (at + 1) & self.mask;
                if (self.entries[at].vtable == vtable) return &self.entries[at];
            }
            return null;
        }

        pub fn knows(self: *const Self, vtable: *const runtime.VTable) bool {
            return self.mask != 0 and self.find(vtable) != null;
        }

        /// TAKES `prepared` when it succeeds.
        pub fn put(self: *Self, allocator: std.mem.Allocator, vtable: *const runtime.VTable, prepared: *ffi.Object, facts: Facts) error{OutOfMemory}!void {
            if ((self.count + 1) * 2 > self.all().len) try self.grow(allocator);
            self.count += 1;
            place(self.entries, self.mask, .{ .vtable = vtable, .prepared = prepared, .facts = facts });
        }

        fn grow(self: *Self, allocator: std.mem.Allocator) error{OutOfMemory}!void {
            const entries = try allocator.alloc(Entry, @max(first_capacity, self.all().len * 2));
            const mask: u32 = @intCast(entries.len - 1);
            for (entries) |*entry| entry.vtable = null;
            for (self.all()) |entry| if (entry.vtable != null) place(entries.ptr, mask, entry);
            allocator.free(self.all());
            self.entries = entries.ptr;
            self.mask = mask;
        }

        fn place(entries: [*]Entry, mask: u32, entry: Entry) void {
            var at = placeOf(entry.vtable.?, mask);
            while (entries[at].vtable != null) at = (at + 1) & mask;
            entries[at] = entry;
        }

        /// The realm leaves its agent's map or is detached, or its cache ends: every wrap of its objects takes the long way
        /// from here, and the handles go. Nothing opens the table again (a wrap learns only in an attached realm). On the
        /// agent's thread, its isolate alive.
        pub fn close(self: *Self, allocator: std.mem.Allocator) void {
            self.isolate = null;
            for (self.all()) |entry| if (entry.vtable != null) ffi.v8_Object_Dispose(entry.prepared);
            allocator.free(self.all());
            self.mask = 0;
            self.count = 0;
        }
    };
}

test "an interface's place in a realm's table is its name's, wherever its vtable lies" {
    const none = struct {};
    const interface: runtime.VTable = .{ .name = "HTMLDivElement", .interface_key = runtime.interfaceKey("HTMLDivElement"), .deinit = null, .methods_ptr = &none };
    const builds: [5]runtime.VTable = @splat(interface);
    for ([_]u32{ 15, 31, 63, 127 }) |mask| for (&builds) |*vtable| try std.testing.expectEqual(PreparedTable(void).placeOf(&builds[0], mask), PreparedTable(void).placeOf(vtable, mask));
}

test "the interfaces most of a page's nodes have are each in a place of their own" {
    const names = [_][]const u8{
        "Text",             "HTMLDivElement",    "HTMLSpanElement",     "HTMLAnchorElement", "HTMLLIElement",    "HTMLParagraphElement",    "HTMLElement",        "HTMLTableCellElement",
        "HTMLImageElement", "HTMLUListElement",  "HTMLTableRowElement", "HTMLButtonElement", "HTMLInputElement", "Comment",                 "HTMLHeadingElement", "HTMLScriptElement",
        "HTMLLinkElement",  "HTMLOptionElement", "SVGPathElement",      "SVGSVGElement",     "HTMLHtmlElement",  "HTMLHeadElement",         "HTMLBodyElement",    "HTMLMetaElement",
        "HTMLStyleElement", "HTMLSourceElement", "HTMLLabelElement",    "HTMLFormElement",   "HTMLTableElement", "HTMLTableSectionElement", "HTMLSelectElement",  "HTMLPictureElement",
    };
    for ([_]u32{ 15, 31, 63, 127 }) |mask| {
        var taken: [128]bool = @splat(false);
        // A table is at most half full.
        for (names[0..@min(names.len, (mask + 1) / 2)]) |name| {
            const vtable: runtime.VTable = .{ .name = name, .interface_key = runtime.interfaceKey(name), .deinit = null, .methods_ptr = &names };
            const place = PreparedTable(void).placeOf(&vtable, mask);
            errdefer std.debug.print("{s} at {d} of {d}\n", .{ name, place, mask + 1 });
            try std.testing.expect(!taken[place]);
            taken[place] = true;
        }
    }
}
