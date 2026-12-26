//! Lane bst598 (GitHub #1125): an attribute's value that nobody has waits a while before it is freed, and one that is had again leaves the others where they are.
//!
//! `rect.setAttribute('x', i & 255)` writes 256 values one after the other, each of which has come round again before its turn to be freed: the table finds its
//! record by its text, and took it out of a ring of 256 by a search from the youngest and a move of all that were younger. That was 1,000 instructions of the
//! 4,400 of such a write, and what an attribute with two values does not pay.
//!
//! - Counted: the instructions of a value that comes back from among 250, against one from among two.
const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const instruction_count = @import("instruction_count");

const attribute_values = dom.attribute_values;

/// An element's attribute that takes one of `texts` after the other.
const Attribute = struct {
    scope: *runtime.BrowserScope,
    texts: []const [8]u8,
    at: usize = 0,
    has: attribute_values.ValueId = .empty,

    fn write(self: *Attribute) !void {
        self.at = (self.at + 1) % self.texts.len;
        const next = try attribute_values.intern(self.scope, &self.texts[self.at]);
        attribute_values.release(self.scope, self.has);
        self.has = next;
    }

    fn writeAll(self: *Attribute) !void {
        for (0..self.texts.len) |_| try self.write();
    }
};

/// The instructions of a write of an attribute that goes round `texts`.
fn aWrite(texts: []const [8]u8) !u64 {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var attribute: Attribute = .{ .scope = &scope, .texts = texts };
    defer attribute_values.release(&scope, attribute.has);
    // Every value has been had, and all but one wait.
    try attribute.writeAll();
    try attribute.writeAll();
    const rounds = @max(1, 500 / texts.len);
    return try instruction_count.perCall(rounds, 3, Attribute.writeAll, .{&attribute}) / texts.len;
}

test "a value that comes back costs the same however many others wait" {
    var texts: [250][8]u8 = undefined;
    for (&texts, 0..) |*text, index| _ = try std.fmt.bufPrint(text, "value{d:0>3}", .{index});
    const among_two = try aWrite(texts[0..2]);
    const among_all = try aWrite(&texts);
    if (among_all > among_two + among_two / 4) {
        std.debug.print("a write of a value that was had before: {d} instructions among two, {d} among {d}\n", .{ among_two, among_all, texts.len });
        return error.TestUnexpectedResult;
    }
}
