//! What the text of a declaration's value says before any grammar is asked, from
//! one look at its bytes (GitHub #766).
//!
//! A value of more than one token is asked, whatever its property: does a
//! function or a block stand open at its end (CSS Syntax 3 5.4.8), is it a
//! CSS-wide keyword alone (Values 4 6.1), does it hold a function that no property
//! takes, or one that is replaced at computed-value time (Values 5, "Arbitrary
//! substitution functions"), and may it name a resource. Each question read the
//! text's tokens by itself, and compared each function's name with every name it
//! asked for. Most values are made of ASCII letters, digits and a few marks, where
//! a token begins and ends is seen from the bytes, and one table has the names:
//! `translate(10px, 2px)`, `rgb(1 2 3 / 50%)`, `opacity 0.3s ease, color 1s`.
//!
//! Any other text - a string, an escape, a comment, a block, a url, something open
//! at the end - is the tokenizer's. Debug builds ask that of every text and
//! compare (properties.checkPlainText, resource_loading.mayHaveResources).

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const substitution = @import("substitution.zig");
const math_values = @import("math_values.zig");

/// A text of plain bytes, more than one token of them, with nothing open at its
/// end: so no CSS-wide keyword, no bad token, no string, no url.
pub const Plain = struct {
    /// It holds random(), whose value a cascade picks (Values 5 8.3).
    numeric_random: bool = false,
    /// It holds an arbitrary substitution function.
    substitution: bool = false,
    /// It holds a function that no property but `content` takes, before any
    /// substitution function.
    unsupported: bool = false,
    /// It holds src(), image-set() or -webkit-image-set(), whose arguments may name a
    /// resource.
    images: bool = false,

    /// A deeper text is the tokenizer's, as a block that deep is no value
    /// (rules.isDeclarationValue).
    const max_depth = 64;

    /// Null for a text that is not plain. (tokenizer.onlyToken answers for a
    /// single token, and is asked first.)
    pub fn of(text: []const u8) ?Plain {
        if (text.len == 0) return null;
        var plain: Plain = .{};
        var depth: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            switch (kinds[text[i]]) {
                .name => {
                    const start = i;
                    i += 1;
                    while (i < text.len and kinds[text[i]] == .name) i += 1;
                    // A function's name: an ident with its "(" behind it. `10px(`
                    // is a dimension's end, `#a(` a hash's.
                    if (i == text.len or text[i] != '(' or !tokenizer.startsPlainIdent(text[start..i])) continue;
                    if (start != 0 and text[start - 1] == '#') continue;
                    if (!plain.note(text[start..i])) return null;
                },
                .mark => i += 1,
                .slash => {
                    i += 1;
                    if (i < text.len and text[i] == '*') return null;
                },
                .open => {
                    if (depth == max_depth) return null;
                    i += 1;
                    depth += 1;
                },
                .close => {
                    i += 1;
                    if (depth == 0) return null;
                    depth -= 1;
                },
                .other => return null,
            }
        }
        return if (depth == 0) plain else null;
    }

    /// The function `name` is in the text. False for url(, whose argument is a
    /// token of its own kind.
    fn note(self: *Plain, name: []const u8) bool {
        if (name.len > longest) {
            if (std.mem.startsWith(u8, name, "--")) self.substitution = true;
            return true;
        }
        var buffer: [longest]u8 = undefined;
        const class = classes.get(std.ascii.lowerString(&buffer, name)) orelse {
            if (name.len > 2 and std.mem.startsWith(u8, name, "--")) self.substitution = true;
            return true;
        };
        switch (class) {
            .url => return false,
            .image => self.images = true,
            .random => if (!self.substitution) {
                self.numeric_random = true;
            },
            .substitution => self.substitution = true,
            .unsupported => if (!self.substitution) {
                self.unsupported = true;
            },
        }
        return true;
    }
};

/// What one look at a text said, for the parse of that text (ParseOptions.look): a
/// write of an inline style asks first whether the value may name a resource.
pub const Look = struct {
    text: []const u8,
    /// `Plain.of` it.
    plain: ?Plain,
    /// It is none that plain_values reads for the property it was written to: the
    /// grammar's.
    left_to_grammar: bool = false,

    pub fn at(text: []const u8) Look {
        return .{ .text = text, .plain = .of(text) };
    }

    /// Whether it is of `text`: the very bytes, not others that say the same.
    pub fn isOf(self: *const Look, text: []const u8) bool {
        return self.text.ptr == text.ptr and self.text.len == text.len;
    }
};

/// The functions that a property's grammar never takes, but `content`'s
/// (properties.containsUnsupportedToken).
pub const unsupported_functions = [_][]const u8{ "attr", "round", "mod", "rem", "abs", "sign", "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "pow", "sqrt", "hypot", "log", "exp", "progress", "calc-size", "if" };

/// Whether the function `name`, with no escape in it, names a resource: url(), src(), image-set(). With `given`, also whether it may be given one: those
/// that are replaced at computed-value time (resource_loading.Asked).
pub fn mayNameResource(name: []const u8, given: bool) bool {
    if (std.mem.startsWith(u8, name, "--")) return given and name.len > 2;
    if (name.len > longest) return false;
    var buffer: [longest]u8 = undefined;
    return switch (classes.get(std.ascii.lowerString(&buffer, name)) orelse return false) {
        .url, .image => true,
        .substitution => given,
        .random, .unsupported => false,
    };
}

const Class = enum { url, image, random, substitution, unsupported };

const longest = blk: {
    var most: usize = 0;
    for (class_list) |entry| most = @max(most, entry[0].len);
    break :blk most;
};

const classes = blk: {
    @setEvalBranchQuota(100_000);
    break :blk std.StaticStringMap(Class).initComptime(class_list);
};

const class_list = blk: {
    @setEvalBranchQuota(100_000);
    var list: []const struct { []const u8, Class } = &.{ .{ "url", .url }, .{ "src", .image }, .{ "image-set", .image }, .{ "-webkit-image-set", .image }, .{ "random", .random } };
    for (substitution.functions) |function| if (function.id != .dashed) {
        list = list ++ .{.{ function.id.name(), Class.substitution }};
    };
    for (unsupported_functions) |name| {
        // Those that are math functions, or substituted, are asked so first.
        if (substitution.functionId(name) != null or math_values.isFunction(.{ .token_type = .function, .value = name })) continue;
        list = list ++ .{.{ name, Class.unsupported }};
    }
    break :blk list;
};

const Kind = enum(u8) { other, name, mark, slash, open, close };

const kinds: [256]Kind = blk: {
    var out: [256]Kind = @splat(.other);
    for (&out, 0..) |*kind, c| if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') {
        kind.* = .name;
    };
    for (" \t\n\r\x0c.,#%+*") |c| out[c] = .mark;
    out['/'] = .slash;
    out['('] = .open;
    out[')'] = .close;
    break :blk out;
};

const testing = std.testing;

test "a value's text looked at once: what is plain, and what it holds" {
    for ([_]struct { []const u8, ?Plain }{
        .{ "translate(10px, 2px)", .{} },
        .{ "1px solid red", .{} },
        .{ "\topacity 0.3s ease,\n  color 1s", .{} },
        .{ "\n\r 1px solid\x0cred", .{} },
        .{ "  inherit red", .{} },
        .{ "  ", .{} },
        .{ "calc(100% - (2 * 1em) / 3)", .{} },
        .{ "rgb(1 2 3 / 50%)", .{} },
        .{ "VAR(--x)", .{ .substitution = true } },
        .{ "calc(1px + var(--x, 2px))", .{ .substitution = true } },
        .{ "--mine(1px)", .{ .substitution = true } },
        .{ "--(1px)", .{} },
        .{ "--a-name-longer-than-any-function-of-css(1px)", .{ .substitution = true } },
        .{ "a-name-longer-than-any-function-of-css(1px)", .{} },
        .{ "random(1px, 2px)", .{ .numeric_random = true } },
        .{ "random(1px, 2px) var(--x)", .{ .numeric_random = true, .substitution = true } },
        .{ "var(--x) random(1px, 2px)", .{ .substitution = true } },
        .{ "sin(1)", if (math_values.isFunction(.{ .token_type = .function, .value = "sin" })) .{} else .{ .unsupported = true } },
        .{ "calc-size(auto, size)", .{ .unsupported = true } },
        .{ "calc-size(auto, size) var(--x)", .{ .unsupported = true, .substitution = true } },
        .{ "var(--x) calc-size(auto, size)", .{ .substitution = true } },
        .{ "image-set(1px)", .{ .images = true } },
        .{ "-webkit-image-set(1px)", .{ .images = true } },
        .{ &(@as([64]u8, @splat('(')) ++ @as([64]u8, @splat(')'))), .{} },
        .{ &(@as([65]u8, @splat('(')) ++ @as([65]u8, @splat(')'))), null },
        // No function: the name is a hash's, or a unit.
        .{ "#var(1px)", .{} },
        .{ "10var(1px)", .{} },
        .{ ".var(--x)", .{ .substitution = true } },
        .{ "1.5var(--x)", .{} },
        .{ "-5var(--x)", .{} },
        .{ "+var(--x)", .{ .substitution = true } },
        // The tokenizer's.
        .{ "", null },
        .{ "url(a.png)", null },
        .{ "a(b", null },
        .{ "a b)", null },
        .{ "\"a\" b", null },
        .{ "a\\62 c d", null },
        .{ "a /* b */ c", null },
        .{ "a /b c", .{} },
        .{ "[a] b", null },
        .{ "{a} b", null },
        .{ "a; b", null },
        .{ "\u{e9} b", null },
        .{ "a\x00 b", null },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualDeep(row[1], Plain.of(row[0]));
    }
}

test "a CSS-wide keyword is one with a space and a newline before it (GitHub #978)" {
    const properties = @import("properties.zig");
    var out: std.ArrayList(properties.Assignment) = .empty;
    defer out.deinit(testing.allocator);
    for ([_][]const u8{ "inherit", "\ninherit", " \ninherit", "\t\r\ninherit\n", " \x0c UNSET " }) |text| {
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text, .{})});
        for ([_]struct { properties.Property, usize }{ .{ .{ .longhand = .color }, 1 }, .{ .{ .shorthand = .margin }, 4 } }) |case| {
            defer {
                for (out.items) |assignment| assignment.value.release();
                out.clearRetainingCapacity();
            }
            try testing.expect(try properties.parseDeclaration(.{ .allocator = testing.allocator }, case[0], text, &out));
            try testing.expectEqual(case[1], out.items.len);
            for (out.items) |assignment| try testing.expect(assignment.value == .css_wide);
        }
    }
}

test "a value's text looked at once is what its tokens say, for every property's parse" {
    // Debug builds compare the two at each text (properties.checkPlainText).
    const properties = @import("properties.zig");
    const pieces = [_][]const u8{ "translate", "rgb", "calc", "var", "VAR", "--x", "env", "random", "random-item", "src", "url", "image-set", "attr", "if", "round", "sin", "calc-size", "inherit", "initial", "red", "(", "(", "(", ")", ")", ")", ",", " ", " ", "/", "*", "#", "+", "-", "--", ".", "%", "1", "2.5", "10px", "1e3", "1e-3", "e", "\n", "\t", "'", "\"", "\\", "\\76 ar", "[", "]", ";", "!", ":", "\u{e9}", "/*", "*/", "0", "00", "_" };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var out: std.ArrayList(properties.Assignment) = .empty;
    defer out.deinit(testing.allocator);
    for (0..20_000) |_| {
        text.clearRetainingCapacity();
        for (0..random.random().uintLessThan(usize, 9)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("{s}\n", .{text.items});
        for ([_]properties.Property{ .{ .longhand = .transform }, .{ .longhand = .content }, .{ .longhand = .color }, .{ .shorthand = .margin } }) |property| {
            _ = try properties.parseDeclaration(.{ .allocator = testing.allocator, .closes_at_eof = random.random().boolean() }, property, text.items, &out);
            for (out.items) |assignment| assignment.value.release();
            out.clearRetainingCapacity();
        }
    }
}
