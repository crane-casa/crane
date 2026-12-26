//! The records of the CSS Parser API (specs/w3c/css-parser-api.md, "Parser Values"; GitHub #223): a rule, a declaration, a block and a function that a page makes
//! of tokens of its own. The draft has their shapes and no steps: each returns what it was made of, the same strings and objects, and its string is the CSS that
//! it stands for. No browser has them, nor the functions of `CSS` that would make them of a text, which Crane does not show.

const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");

const Allocator = std.mem.Allocator;
const JSValue = runtime.JSValue;

/// Writes the CSS of a record.
pub const Text = struct {
    realm: runtime.Context,
    /// Of an arena, whose end is that of the text's parts.
    arena: Allocator,
    out: std.ArrayList(u8) = .empty,

    pub fn add(self: *Text, text: []const u8) !void {
        try self.out.appendSlice(self.arena, text);
    }

    /// The tokens of `list`, a frozen array, as they are: a page that wants white space between two of them has it as a token ("whitespace and delims all get
    /// parsed into DOMStrings").
    pub fn addTokens(self: *Text, list: JSValue) !void {
        for (try self.stringsOf(list)) |token| try self.add(token);
    }

    /// A rule's prelude, away from what is before it.
    pub fn addPrelude(self: *Text, list: JSValue) !void {
        const start = self.out.items.len;
        try self.addTokens(list);
        if (start != 0 and self.out.items.len > start and !std.ascii.isWhitespace(self.out.items[start])) try self.out.insert(self.arena, start, ' ');
    }

    /// The rules of `list` as a rule's body.
    pub fn addBody(self: *Text, list: JSValue) !void {
        try self.add(if (self.out.items.len == 0) "{" else " {");
        for (try self.stringsOf(list)) |rule| {
            try self.add(" ");
            try self.add(rule);
        }
        try self.add(" }");
    }

    /// A function's arguments: `list` is an array of arrays of tokens.
    pub fn addArguments(self: *Text, list: JSValue) !void {
        const arguments = try engine.convertToSequenceOfObjects(self.realm, list, self.arena);
        defer for (arguments) |argument| argument.release();
        for (arguments, 0..) |argument, i| {
            if (i != 0) try self.add(", ");
            try self.addTokens(argument.value);
        }
    }

    fn stringsOf(self: *Text, list: JSValue) ![]const []u8 {
        return (try engine.convertToSequenceOfDOMStrings(self.realm, list, self.arena)) orelse &.{};
    }
};

/// The string of `record`, OWNED by the caller: what `write` adds to a text of it.
pub fn textOf(record: *runtime.Instance, write: *const fn (record: *runtime.Instance, text: *Text) anyerror!void) ![]const u8 {
    var arena: std.heap.ArenaAllocator = .init(record.ctx.allocator);
    defer arena.deinit();
    var text: Text = .{ .realm = record.ctx, .arena = arena.allocator() };
    try write(record, &text);
    return record.ctx.allocator.dupe(u8, text.out.items);
}
