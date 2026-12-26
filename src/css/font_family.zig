//! CSS Fonts4 §2.1 and CSS Shadow1 §4.2: owned, tree-scoped family names.
//! CSSOM serialization discards the scope but value equality preserves it.
const std = @import("std");
const invariant = @import("invariant");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const tokenizer = @import("tokenizer.zig");
const owned_room = @import("owned_room.zig");
const Allocator = std.mem.Allocator;
const Value = values.Value;
pub const TreeScopeRef = @FieldType(@import("cascade.zig").Source, "tree_scope");

pub const Generic = enum {
    serif,
    sans_serif,
    cursive,
    fantasy,
    monospace,
    system_ui,
    math,
    ui_serif,
    ui_sans_serif,
    ui_monospace,
    ui_rounded,

    pub fn name(self: Generic) []const u8 {
        return switch (self) {
            .sans_serif => "sans-serif",
            .system_ui => "system-ui",
            .ui_serif => "ui-serif",
            .ui_sans_serif => "ui-sans-serif",
            .ui_monospace => "ui-monospace",
            .ui_rounded => "ui-rounded",
            inline else => |g| @tagName(g),
        };
    }

    /// Whether every system has a font for it, so that it ends a list. Any other one "must be treated as not matching anything" where there is none (CSS Fonts 4
    /// 2.1.3), and the next family counts.
    pub fn isEverywhere(self: Generic) bool {
        return switch (self) {
            .serif, .sans_serif, .monospace, .system_ui => true,
            .cursive, .fantasy, .math, .ui_serif, .ui_sans_serif, .ui_monospace, .ui_rounded => false,
        };
    }

    pub fn parse(text: []const u8) ?Generic {
        inline for (@typeInfo(Generic).@"enum".field_values) |field_value| {
            const g: Generic = @fromBackingInt(@intCast(field_value));
            if (std.ascii.eqlIgnoreCase(text, g.name())) return g;
        }
        return null;
    }
};

pub const FamilyRef = union(enum) {
    named: struct { name: []const u8, scope: TreeScopeRef = .{} },
    generic: Generic,

    pub fn eql(a: FamilyRef, b: FamilyRef) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .generic => |g| g == b.generic,
            .named => |n| n.scope.serial == b.named.scope.serial and std.mem.eql(u8, n.name, b.named.name),
        };
    }
};

/// The families of a font-family, in one block of memory: this, the families
/// behind it, and behind those the value's text and each name (GitHub #918).
pub const Families = struct {
    refs: std.atomic.Value(u32) = .init(1),
    /// How many bytes stand behind this in its one block of memory: the families, the
    /// text and the names that are not a part of it. One that was written over may need
    /// fewer (`writeOver`).
    room: u32,
    allocator: Allocator,
    items: []const FamilyRef,
    /// What CSSOM serializes.
    text: []const u8,

    comptime {
        std.debug.assert(@alignOf(FamilyRef) <= @alignOf(Families) and @sizeOf(Families) % @alignOf(FamilyRef) == 0);
    }

    /// Copies every borrowed name. The caller's input is never consumed.
    pub fn create(allocator: Allocator, items: []const FamilyRef) Allocator.Error!*Families {
        invariant.assert(items.len > 0, @src());
        var length: usize = 0;
        for (items) |item| length += writtenLength(item) orelse return createEscaped(allocator, items);
        return createOf(allocator, items, length + 2 * (items.len - 1));
    }

    /// `create` of families whose text has `length` bytes, none of them escaped.
    fn createOf(allocator: Allocator, items: []const FamilyRef, length: usize) Allocator.Error!*Families {
        const self = try inRoom(allocator, items.len * @sizeOf(FamilyRef) + length);
        self.place(items, length);
        return self;
    }

    /// Memory for a value with `room` bytes behind it, of which the families are to be placed.
    fn inRoom(allocator: Allocator, room: usize) Allocator.Error!*Families {
        const bytes = std.math.cast(u32, room) orelse return error.OutOfMemory;
        // std's `alloc` fills what it gives, in every safe build.
        const memory = allocator.rawAlloc(@sizeOf(Families) + room, .of(Families), @returnAddress()) orelse return error.OutOfMemory;
        const self: *Families = @ptrCast(@alignCast(memory));
        self.* = .{ .room = bytes, .allocator = allocator, .items = &.{}, .text = "" };
        return self;
    }

    /// The families and their text of `length` bytes, in this value's room. A name is the
    /// part of the text that says it.
    fn place(self: *Families, items: []const FamilyRef, length: usize) void {
        const memory = @as([*]u8, @ptrCast(self)) + @sizeOf(Families);
        const own: []FamilyRef = @as([*]FamilyRef, @ptrCast(@alignCast(memory)))[0..items.len];
        const text = memory[items.len * @sizeOf(FamilyRef) ..][0..length];
        var at: usize = 0;
        for (own, items, 0..) |*family, item, i| {
            if (i != 0) {
                text[at..][0..2].* = ", ".*;
                at += 2;
            }
            switch (item) {
                .generic => |g| {
                    @memcpy(text[at..][0..g.name().len], g.name());
                    at += g.name().len;
                    family.* = item;
                },
                .named => |n| {
                    const quotes = @intFromBool(!canUnquote(n.name));
                    if (quotes != 0) text[at] = '"';
                    const name = text[at + quotes ..][0..n.name.len];
                    @memcpy(name, n.name);
                    at += quotes + name.len;
                    if (quotes != 0) text[at] = '"';
                    at += quotes;
                    family.* = .{ .named = .{ .name = name, .scope = n.scope } };
                },
            }
        }
        invariant.assert(at == length, @src());
        self.items = own;
        self.text = text;
    }

    /// `items`, which borrow nothing of this value and whose text has `length` bytes, over
    /// its own where nobody else has it and they have room: whether it says something else
    /// now. Null, and nothing is done, otherwise.
    fn writeOver(self: *Families, items: []const FamilyRef, length: usize) ?bool {
        if (self.refs.load(.acquire) != 1 or items.len * @sizeOf(FamilyRef) + length > self.room) return null;
        if (self.items.len == items.len) {
            for (self.items, items) |a, b| if (!a.eql(b)) break else return false;
        }
        self.place(items, length);
        return true;
    }

    /// `create` of families one of whose names has a byte that its text escapes.
    fn createEscaped(allocator: Allocator, items: []const FamilyRef) Allocator.Error!*Families {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var names: usize = 0;
        for (items, 0..) |item, i| {
            if (i != 0) try out.appendSlice(allocator, ", ");
            switch (item) {
                .generic => |g| try out.appendSlice(allocator, g.name()),
                .named => |n| {
                    names += n.name.len;
                    if (canUnquote(n.name)) try out.appendSlice(allocator, n.name) else try values.appendString(n.name, &out, allocator);
                },
            }
        }
        const self = try inRoom(allocator, items.len * @sizeOf(FamilyRef) + out.items.len + names);
        const memory = @as([*]u8, @ptrCast(self)) + @sizeOf(Families);
        const own: []FamilyRef = @as([*]FamilyRef, @ptrCast(@alignCast(memory)))[0..items.len];
        var left = memory[items.len * @sizeOf(FamilyRef) ..][0 .. out.items.len + names];
        const text = left[0..out.items.len];
        @memcpy(text, out.items);
        left = left[text.len..];
        for (own, items) |*family, item| family.* = switch (item) {
            .generic => item,
            .named => |n| named: {
                const name = left[0..n.name.len];
                @memcpy(name, n.name);
                left = left[name.len..];
                break :named .{ .named = .{ .name = name, .scope = n.scope } };
            },
        };
        self.items = own;
        self.text = text;
        return self;
    }

    pub fn ref(self: *Families) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    pub fn unref(self: *Families) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const memory: [*]u8 = @ptrCast(self);
        self.allocator.rawFree(memory[0 .. @sizeOf(Families) + self.room], .of(Families), @returnAddress());
    }

    pub fn eql(self: *const Families, other: *const Families) bool {
        if (self == other) return true;
        if (self.items.len != other.items.len) return false;
        for (self.items, other.items) |a, b| if (!a.eql(b)) return false;
        return true;
    }

    /// Shadow1 §4.2: capture the winning declaration's tree at computation.
    /// The cascade inherits the resulting value directly, without recapture.
    pub fn capture(self: *Families, allocator: Allocator, scope: TreeScopeRef) Allocator.Error!*Families {
        var different = false;
        for (self.items) |item| if (item == .named and item.named.scope.serial != scope.serial) {
            different = true;
            break;
        };
        if (!different) {
            self.ref();
            return self;
        }
        const scoped = try allocator.dupe(FamilyRef, self.items);
        defer allocator.free(scoped);
        for (scoped) |*item| if (item.* == .named) {
            item.named.scope = scope;
        };
        return create(allocator, scoped);
    }
};

fn reserved(text: []const u8) bool {
    return values.CssWide.parse(text) != null or std.ascii.eqlIgnoreCase(text, "default");
}

/// Fonts4 / CSSOM: optional quotes are omitted for an unchanged ident list.
/// Q40: CSS-wide words anywhere keep quotes (Chrome/Safari); a generic is
/// reserved only at the beginning (Firefox/Safari omit quotes in Foo serif).
fn canUnquote(name: []const u8) bool {
    var words = std.mem.splitScalar(u8, name, ' ');
    var first = true;
    while (words.next()) |word| {
        if (word.len == 0 or reserved(word)) return false;
        if (first and Generic.parse(word) != null) return false;
        first = false;
        const start: usize = if (word[0] == '-') 1 else 0;
        if (start == word.len) return false;
        if (!(word[start] >= 0x80 or std.ascii.isAlphabetic(word[start]) or word[start] == '_' or (start == 1 and word[start] == '-'))) return false;
        for (word) |byte| if (!(byte >= 0x80 or std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_')) return false;
    }
    return !first;
}

/// How many bytes a family takes in a text (`Families.place`); null for a name with a
/// byte that values.appendString escapes.
fn writtenLength(item: FamilyRef) ?usize {
    const name = switch (item) {
        .generic => |g| return g.name().len,
        .named => |n| n.name,
    };
    if (canUnquote(name)) return name.len;
    for (name) |c| if (c < ' ' or c == '"' or c == '\\' or c == 0x7f) return null;
    return name.len + 2;
}

/// The families `text` names, when each is written as nearly every one is: words of
/// ASCII letters, digits, `-` and `_` with one space between them, or a string of
/// ASCII with no escape. Null for any other text, and for one that names none,
/// which `parse` reads (GitHub #918).
///
/// `was` is the value that the declaration has now, if it has one.
pub fn readPlain(allocator: Allocator, text: []const u8, was: ?*Families) Allocator.Error!?owned_room.Over(Families) {
    var room = owned_room.unfilled([12]FamilyRef);
    const items = &room;
    var count: usize = 0;
    var at: usize = 0;
    while (true) : (at += 1) {
        while (at < text.len and text[at] == ' ') at += 1;
        if (at == text.len or count == items.len) return null;
        const start = at;
        if (text[at] == '"' or text[at] == '\'') {
            at += 1;
            while (at < text.len and text[at] != text[start]) : (at += 1) if (text[at] < ' ' or text[at] > '~' or text[at] == '\\') return null;
            if (at == text.len) return null;
            items[count] = .{ .named = .{ .name = text[start + 1 .. at] } };
            at += 1;
        } else {
            var words: usize = 0;
            var end = start;
            var generic: ?Generic = null;
            while (true) {
                const word = at;
                while (at < text.len and (std.ascii.isAlphanumeric(text[at]) or text[at] == '-' or text[at] == '_')) at += 1;
                if (at == word or !tokenizer.startsPlainIdent(text[word..at])) return null;
                // A generic's name with another word behind it is no family.
                if (generic != null) return null;
                if (words == 0) generic = Generic.parse(text[word..at]);
                words += 1;
                end = at;
                // The next word is one space away.
                if (at + 1 >= text.len or text[at] != ' ' or text[at + 1] == ' ' or text[at + 1] == ',') break;
                at += 1;
            }
            const name = text[start..end];
            if (words == 1 and generic == null and reserved(name)) return null;
            items[count] = if (generic) |g| .{ .generic = g } else .{ .named = .{ .name = name } };
        }
        count += 1;
        while (at < text.len and text[at] == ' ') at += 1;
        if (at == text.len) {
            var length = 2 * (count - 1);
            for (items[0..count]) |item| length += writtenLength(item) orelse return .{ .new = try Families.createEscaped(allocator, items[0..count]) };
            if (was) |families| if (families.writeOver(items[0..count], length)) |changed| return if (changed) .written else .same;
            return .{ .new = try Families.createOf(allocator, items[0..count], length) };
        }
        if (text[at] != ',') return null;
    }
}

pub fn parse(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Value {
    const allocator = options.allocator;
    var items: std.ArrayList(FamilyRef) = .empty;
    defer {
        for (items.items) |item| if (item == .named) allocator.free(item.named.name);
        items.deinit(allocator);
    }
    while (true) {
        const first = stream.peek();
        const family: FamilyRef = switch (first.token_type) {
            .string => blk: {
                _ = stream.next();
                break :blk .{ .named = .{ .name = try tokenizer.decode(allocator, first.stringContents()) } };
            },
            .ident => blk: {
                var name: std.ArrayList(u8) = .empty;
                defer name.deinit(allocator);
                var generic: ?Generic = null;
                var words: usize = 0;
                while (stream.peek().token_type == .ident) : (words += 1) {
                    const token = stream.next();
                    const decoded = try tokenizer.decode(allocator, token.value);
                    defer allocator.free(decoded);
                    if (words == 0) generic = Generic.parse(decoded) else {
                        // Q40: leading generic + another word is invalid.
                        if (generic != null) return null;
                        try name.append(allocator, ' ');
                    }
                    try name.appendSlice(allocator, decoded);
                }
                if (generic) |g| break :blk .{ .generic = g };
                // Q40: reserved words inside a multiword family are valid.
                if (words == 1 and reserved(name.items)) return null;
                break :blk .{ .named = .{ .name = try name.toOwnedSlice(allocator) } };
            },
            else => return null,
        };
        errdefer if (family == .named) allocator.free(family.named.name);
        try items.append(allocator, family);
        if (stream.peek().token_type != .comma) break;
        _ = stream.next();
    }
    return .{ .font_family = try Families.create(allocator, items.items) };
}
