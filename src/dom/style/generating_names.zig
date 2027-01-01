//! Which elements a style may give a text of its own (`::before { content: "New" }`), by their names alone: for who asks it of many elements whose style nobody has read yet
//! (dom.paint_timing, for the largest paint; GitHub #2460). One of github.com's pages has some 3,000 elements, and a style is read in 10,000 instructions.
//!
//! An element that is not named here has none. One that is may have one: its style says it. The names are the keys under which the sheets have the rules for ::before, ::after and ::marker
//! (sheet.zig `Buckets.generated`), of those rules whose `content` has a text in it. An icon's letter is one; the empty text of a box that is drawn is none.

const std = @import("std");
const element_data = @import("../element_data.zig");
const css = @import("css");
const engine_mod = @import("engine.zig");
const selector_matching = @import("../selector_matching.zig");
const sheet = @import("sheet.zig");

const Allocator = std.mem.Allocator;
const StyleEngine = engine_mod.StyleEngine;

pub const GeneratingNames = struct {
    arena: std.heap.ArenaAllocator,
    /// The sheets that it was read of (StyleEngine.generation); 0 for none.
    generation: u64 = 0,
    /// Any element may have one: a rule names none, or looks into another tree.
    all: bool = false,
    // tombstones: nothing is taken out.
    names: std.AutoHashMapUnmanaged(u64, void) = .empty,
    attributes: std.ArrayListUnmanaged([]const u8) = .empty,

    const Kind = enum(u64) { id, class, tag };

    pub fn init(allocator: Allocator) GeneratingNames {
        return .{ .arena = .init(allocator) };
    }

    pub fn deinit(self: *GeneratingNames) void {
        self.arena.deinit();
    }

    /// As the sheets of `engine` are now.
    pub fn read(self: *GeneratingNames, engine: *const StyleEngine) Allocator.Error!void {
        if (self.generation == engine.generation and !self.all) return;
        _ = self.arena.reset(.retain_capacity);
        self.names = .empty;
        self.attributes = .empty;
        self.all = false;
        self.generation = 0;
        const active = if (engine.active) |*active| active else return self.knowsNothing();
        // (A sheet has come that nobody has read.)
        if (active.sheets_version != engine.sheets_version) return self.knowsNothing();
        for (active.sheets.items) |*one| try self.add(one.contents, active.quirks);
        if (active.scopes.held) |held| for (held.map.values()) |*scope| for (scope.sheets.items) |*one| try self.add(one.contents, active.quirks);
        // (The browser's own sheet, whose quotation marks these are.)
        try self.names.put(self.arena.allocator(), hash(.tag, "q"), {});
        self.generation = engine.generation;
    }

    /// Nothing is known.
    fn knowsNothing(self: *GeneratingNames) void {
        self.all = true;
    }

    fn add(self: *GeneratingNames, contents: *const sheet.Contents, quirks: bool) Allocator.Error!void {
        const facts = contents.known_facts orelse {
            self.all = true;
            return;
        };
        if (self.all or !facts.generated) return;
        const keyed = &contents.buckets.generated;
        // (In a document in quirks mode a name is another one in capitals.)
        if (quirks or looksElsewhere(contents) or givesText(contents, keyed.universal.items)) {
            self.all = true;
            return;
        }
        const allocator = self.arena.allocator();
        inline for (.{ &keyed.id, &keyed.class, &keyed.tag }, .{ Kind.id, Kind.class, Kind.tag }) |map, kind| {
            var each = map.iterator();
            while (each.next()) |entry| if (givesText(contents, entry.value_ptr.items)) try self.names.put(allocator, hash(kind, entry.key_ptr.*), {});
        }
        var each = keyed.attribute.iterator();
        while (each.next()) |entry| if (givesText(contents, entry.value_ptr.items)) try self.attributes.append(allocator, try allocator.dupe(u8, entry.key_ptr.*));
    }

    /// Whether a rule gives a text to an element of another tree: to the host of the one that its sheet is in, to what is in a slot there, or to a part of a tree in it.
    fn looksElsewhere(contents: *const sheet.Contents) bool {
        for (contents.buckets.pseudo.items) |index| if (selector_matching.featurelessAllows(&contents.rules.items[index].complex.compound) and givesText(contents, &.{index})) return true;
        return givesText(contents, contents.buckets.slotted.items) or givesText(contents, contents.buckets.part.items);
    }

    fn givesText(contents: *const sheet.Contents, rules: []const u32) bool {
        for (rules) |index| {
            const rule = &contents.rules.items[index];
            // One whose declarations nobody has read yet is asked by its text first: most are not read for this.
            if (rule.block.kind.unread) {
                const text = contents.style_rules.items[rule.position].unreadText();
                if (std.mem.indexOfScalar(u8, text, '\\') == null and std.ascii.findIgnoreCase(text, "content") == null and std.ascii.findIgnoreCase(text, "all") == null) continue;
            }
            // (Where there is no memory to read its declarations, it may.)
            const block = rule.declarations(contents) catch return true;
            for (block.entries.items) |*entry| switch (entry.*) {
                .typed => |*declaration| if (declaration.longhand == .content) {
                    // (What is written with attr() or var() is made for each element.)
                    if (declaration.value != .value) return true;
                    switch (declaration.value.value) {
                        .keyword => {},
                        .content => |content| for (content.items) |*item| if (item.kind != .image and (item.kind != .text or item.text.len != 0)) return true,
                        else => return true,
                    }
                },
                .unparsed => |unparsed| if (std.mem.eql(u8, unparsed.name, "content") or std.mem.eql(u8, unparsed.name, "all")) return true,
                .custom => {},
            };
        }
        return false;
    }

    /// Whether a style may give the element of `data` one.
    pub fn mayName(self: *const GeneratingNames, data: element_data.View) bool {
        if (self.all or self.names.contains(hash(.tag, data.name.local_name))) return true;
        const id = element_data.getAttributeValue(data, "id", null);
        if (id.len != 0 and self.names.contains(hash(.id, id))) return true;
        var classes = std.mem.tokenizeAny(u8, element_data.getAttributeValue(data, "class", null), " \t\n\r\x0c");
        while (classes.next()) |class| if (self.names.contains(hash(.class, class))) return true;
        for (self.attributes.items) |attribute| if (element_data.hasAttribute(data, attribute)) return true;
        return false;
    }

    fn hash(kind: Kind, name: []const u8) u64 {
        return std.hash.Wyhash.hash(@backingInt(kind), name);
    }
};
