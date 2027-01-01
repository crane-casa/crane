//! Which elements the style sheets of a document may hide, by their names alone, for who asks whether something of the page is seen and has no style read for it (dom.paint_timing; GitHub #2589). The
//! first style of a process has the browser's own sheets read, and the first of a document its rules filed and its cascade kept: nearly a megabyte, in a page that asks for no style itself.
//!
//! An element that is not named here is hidden by no sheet: what its markup says holds. One that is may be: its style says it. What a rule counts for is what it says, not whether it wins: a
//! `visibility: hidden` that another rule takes back names its elements all the same.

const std = @import("std");
const css = @import("css");
const selector = @import("selector");
const runtime = @import("runtime");
const element_data = @import("../element_data.zig");
const hooks = @import("hooks.zig");
const sheet = @import("sheet.zig");
const ElementNames = @import("element_names.zig").ElementNames;
const StyleEngine = @import("engine.zig").StyleEngine;

const Allocator = std.mem.Allocator;
const Contents = sheet.Contents;
const MediaValues = css.media_queries.MediaValues;
const SheetRecord = sheet.SheetRecord;

pub const HidingNames = struct {
    arena: std.heap.ArenaAllocator,
    /// What it was read of (`stampOf`).
    stamp: u64 = 0,
    media: MediaValues = .{},
    /// The elements that a rule may hide, themselves or what is in them.
    names: ElementNames = .{},
    /// A rule of a shadow tree may hide its host, or what is in a slot of its.
    hosts: bool = false,
    slotted: bool = false,
    /// A text may not be seen before its font is there.
    fonts: bool = false,

    /// What the sheets paint behind the whole page: nothing, a color that is seen, or what the styles alone say.
    pub const Background = enum { none, painted, asks };

    /// The page's own two elements, as far as there are any.
    pub const PageItself = [2]?element_data.View;

    pub fn init(allocator: Allocator) HidingNames {
        return .{ .arena = .init(allocator) };
    }

    pub fn deinit(self: *HidingNames) void {
        self.arena.deinit();
    }

    /// As the sheets of `document`, whose engine `engine` is, are now. A sheet that nobody has parsed yet is parsed only where its text has a word for it (`wordsOf`).
    pub fn read(self: *HidingNames, engine: *const StyleEngine, document: *runtime.Instance) Allocator.Error!void {
        const media = hooks.mediaValues(document);
        var stamp: Stamp = .{};
        stamp.hash.update(std.mem.asBytes(&engine.sheets_version));
        try eachSheet(engine, document, &stamp, Stamp.take);
        const now = stamp.hash.final() | 1;
        if (self.stamp == now and self.media.eql(media)) return;
        _ = self.arena.reset(.retain_capacity);
        self.* = .{ .arena = self.arena };
        // (The one that DevTools shows the page with is no owner's.)
        if (engine.rare) |rare| self.names.all = rare.inspector_sheet != null;
        var reader: Reader = .{ .to = self, .document = document, .media = &media };
        try eachSheet(engine, document, &reader, Reader.take);
        // What fades in is not seen at first: one that is given a transition may be on its way from what hides it.
        if (reader.fades) {
            reader.what = .transitions;
            try eachSheet(engine, document, &reader, Reader.take);
        }
        self.stamp = now;
        self.media = media;
    }

    /// What they paint behind the whole page, whose own two elements are `page`. (Asked only where nothing else of the page is seen.)
    pub fn background(self: *HidingNames, engine: *const StyleEngine, document: *runtime.Instance, page: PageItself) Allocator.Error!Background {
        if (engine.rare) |rare| if (rare.inspector_sheet != null) return .asks;
        const media = hooks.mediaValues(document);
        var reader: Reader = .{ .to = self, .document = document, .media = &media, .what = .backgrounds, .page = page };
        try eachSheet(engine, document, &reader, Reader.take);
        return reader.background;
    }

    /// Whether a style may say of the element of `data` that it is hidden, or what is in it.
    pub fn mayHide(self: *const HidingNames, data: element_data.View, is_host: bool, is_slotted: bool) bool {
        return self.hosts and is_host or self.slotted and is_slotted or self.names.mayName(data);
    }

    const Stamp = struct {
        hash: std.hash.Wyhash = .init(0),

        fn take(self: *Stamp, record: *SheetRecord) Allocator.Error!void {
            self.hash.update(std.mem.asBytes(&@as([3]u64, .{ @intFromPtr(record), record.contents_version, @intFromBool(record.disabled) })));
        }
    };

    const Reader = struct {
        to: *HidingNames,
        document: *runtime.Instance,
        media: *const MediaValues,
        what: enum { hiding, transitions, backgrounds } = .hiding,
        /// A rule hides by what a transition goes from step by step.
        fades: bool = false,
        page: PageItself = .{ null, null },
        background: Background = .none,

        fn take(self: *Reader, record: *SheetRecord) Allocator.Error!void {
            return self.takeWithImports(record, 0);
        }

        fn takeWithImports(self: *Reader, record: *SheetRecord, depth: usize) Allocator.Error!void {
            if (depth > 16 or record.disabled or !record.mediaMatches(self.media)) return;
            if (record.rules == null) if (record.text) |text| {
                const words = wordsOf(text);
                if (!self.wants(words) and !words.imports and !(words.fonts and self.what == .hiding)) return;
            };
            var url_context = record.urlContext(self.document);
            const contents = try record.contentsOf(record.parseOptions(&url_context));
            try contents.fileFor(self.media, @import("engine.zig").isQuirks(self.document));
            try self.takeContents(contents);
            for (contents.imports.items) |*import| {
                if (!import.media.matches(self.media)) continue;
                try self.takeWithImports(import.child orelse continue, depth + 1);
            }
        }

        fn wants(self: *const Reader, words: Words) bool {
            return switch (self.what) {
                .hiding => words.hides,
                .transitions => words.moves,
                .backgrounds => words.paints,
            };
        }

        fn takeContents(self: *Reader, contents: *const Contents) Allocator.Error!void {
            if (self.what == .hiding) for (contents.font_rules.items) |*font| {
                self.to.fonts = self.to.fonts or !isSwapped(&font.rule.data.font_face.block);
            };
            for (contents.rules.items) |*rule| {
                // (A pseudo-element of an element hides none. That of ::slotted() and of ::part() has its name in the selector alone.)
                if (rule.pseudo != null or !contents.mayApply(rule)) continue;
                // One whose declarations nobody has read yet is asked by its text first: most are not read for this.
                if (rule.block.kind.unread and !self.wants(wordsOf(contents.style_rules.items[rule.position].unreadText()))) continue;
                const says = saidBy(rule, contents);
                switch (self.what) {
                    .hiding => {
                        self.fades = self.fades or says.fades;
                        if (says.hides) try self.names(rule);
                    },
                    .transitions => if (says.moves) try self.names(rule),
                    .backgrounds => if (says.background != .none) self.paints(rule, says.background),
                }
            }
        }

        fn names(self: *Reader, rule: *const sheet.RuleData) Allocator.Error!void {
            const to = self.to;
            const arena = to.arena.allocator();
            for (rule.complex.compound.simple_selectors) |*simple| switch (simple.*) {
                .PseudoElement => |pseudo| {
                    if (std.mem.eql(u8, pseudo.name, "part")) return to.names.add(arena, .attribute, "part");
                    to.slotted = true;
                    return;
                },
                .PseudoClass => |pseudo| switch (pseudo.kind) {
                    .Host => {
                        to.hosts = true;
                        return;
                    },
                    .Root => return to.names.add(arena, .tag, "html"),
                    else => {},
                },
                else => {},
            };
            const keys = sheet.keysOfSubject(&rule.complex.compound);
            if (keys.len == 0) to.names.all = true;
            for (keys.items[0..keys.len]) |key| try to.names.add(arena, switch (key.kind) {
                .id => .id,
                .class => .class,
                .attribute => .attribute,
                .tag => .tag,
            }, key.value);
        }

        /// A rule gives a background, `color`, to what it is for.
        fn paints(self: *Reader, rule: *const sheet.RuleData, color: Background) void {
            var is_sure = rule.complex.combinators.len == 0 and rule.condition == null and rule.scope == null and !rule.starting;
            const is_for = for (self.page) |one| {
                if (mayBe(one orelse continue, &rule.complex.compound, &is_sure)) break true;
            } else false;
            if (!is_for) return;
            // Two that are not one color are the cascade's to choose from.
            const to = &self.background;
            to.* = if (!is_sure or color == .asks or to.* != .none and to.* != color) .asks else color;
        }
    };
};

/// What a rule says of what is seen.
const Said = struct {
    hides: bool = false,
    /// It hides by an opacity or a visibility.
    fades: bool = false,
    /// It gives a transition.
    moves: bool = false,
    /// `.none`: it gives no background color. (A color that nobody sees is `.asks`: another rule's may stand behind it.)
    background: HidingNames.Background = .none,
};

/// What the properties that a text names may say: of a sheet that nobody has parsed, or of one rule of it.
const Words = packed struct { hides: bool = false, moves: bool = false, paints: bool = false, fonts: bool = false, imports: bool = false };

const everything: Words = .{ .hides = true, .moves = true, .paints = true, .fonts = true, .imports = true };

/// What `text`, CSS as it is written, may say. Each name of a property stands before a colon, and there is nothing else to look at; of what is not written plainly all is said.
fn wordsOf(text: []const u8) Words {
    if (std.mem.indexOfScalar(u8, text, '\\') != null) return everything;
    var words: Words = .{};
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, ':')) |colon| : (at = colon + 1) {
        var end = colon;
        while (end > at and std.ascii.isWhitespace(text[end - 1])) end -= 1;
        // (A comment.)
        if (end > at and text[end - 1] == '/') return everything;
        var start = end;
        while (start > at and (std.ascii.isAlphanumeric(text[start - 1]) or text[start - 1] == '-')) start -= 1;
        var lower: [20]u8 = undefined;
        if (end - start > lower.len or end - start < 3) continue;
        const Property = enum { display, seen, opacity, moving, transition, background, all };
        const properties: std.StaticStringMap(Property) = .initComptime(.{
            .{ "display", .display },       .{ "visibility", .seen },                .{ "content-visibility", .seen },
            .{ "opacity", .opacity },       .{ "animation", .moving },               .{ "animation-name", .moving },
            .{ "transition", .transition }, .{ "transition-duration", .transition }, .{ "transition-property", .transition },
            .{ "background", .background }, .{ "background-color", .background },    .{ "all", .all },
        });
        const name = std.ascii.lowerString(&lower, text[start..end]);
        const property = properties.get(if (std.mem.startsWith(u8, name, "-webkit-")) name["-webkit-".len..] else name) orelse continue;
        const rest = text[colon + 1 ..];
        const value = std.mem.trim(u8, rest[0 .. std.mem.indexOfAny(u8, rest, ";}") orelse rest.len], " \t\n\r\x0c");
        switch (property) {
            .all => return everything,
            // (One in parentheses is no keyword: `var(--shown)`.)
            .display => words.hides = words.hides or std.mem.indexOfScalar(u8, value, '(') != null or std.ascii.findIgnoreCase(value, "none") != null or std.ascii.findIgnoreCase(value, "revert") != null,
            .seen => words.hides = words.hides or !std.ascii.eqlIgnoreCase(value, "visible"),
            .opacity => words.hides = words.hides or !std.mem.eql(u8, value, "1"),
            .moving => words.hides = words.hides or !std.ascii.eqlIgnoreCase(value, "none"),
            .transition => words.moves = true,
            .background => words.paints = true,
        }
    }
    at = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, '@')) |mark| : (at = mark + 1) {
        const rest = text[mark + 1 ..];
        words.imports = words.imports or std.ascii.startsWithIgnoreCase(rest, "import");
        words.fonts = words.fonts or std.ascii.startsWithIgnoreCase(rest, "font-face");
    }
    return words;
}

fn saidBy(rule: *const sheet.RuleData, contents: *const Contents) Said {
    var said: Said = .{};
    // (Where there is no memory to read its declarations, it may say anything.)
    const block = rule.declarations(contents) catch return .{ .hides = true, .fades = true, .moves = true, .background = .asks };
    for (block.entries.items) |*entry| switch (entry.*) {
        .typed => |*declaration| {
            const value: ?css.style_values.Value = if (declaration.value == .value) declaration.value.value else null;
            switch (declaration.longhand) {
                .display => said.hides = said.hides or value == null or value.? != .display or value.?.display.box == .none,
                .visibility => if (!isKeyword(value, .visible)) {
                    said.hides = true;
                    said.fades = true;
                },
                .opacity => if (!isMoreThanNothing(value)) {
                    said.hides = true;
                    said.fades = true;
                },
                .content_visibility => said.hides = said.hides or !isKeyword(value, .visible),
                .animation_name => said.hides = said.hides or !isKeyword(value, .none),
                .transition_property, .transition_duration => said.moves = true,
                .background_color => said.background = backgroundOf(value),
                else => {},
            }
        },
        // (What is written with var() is made for each element.)
        .unparsed => |unparsed| {
            const name = unparsed.name;
            const is_all = std.mem.eql(u8, name, "all");
            const fades = is_all or std.mem.indexOf(u8, name, "visibility") != null or std.mem.indexOf(u8, name, "opacity") != null;
            said.fades = said.fades or fades;
            said.hides = said.hides or fades or std.mem.eql(u8, name, "display") or std.mem.startsWith(u8, name, "animation");
            said.moves = said.moves or is_all or std.mem.startsWith(u8, name, "transition");
            if (is_all or std.mem.startsWith(u8, name, "background")) said.background = .asks;
        },
        .custom => {},
    };
    return said;
}

/// Whether the texts that want the face of `block` are seen in another until it is there (`font-display: swap`).
fn isSwapped(block: *const css.declarations.DeclarationBlock) bool {
    for (block.entries.items) |*entry| if (entry.* == .unparsed and std.mem.eql(u8, entry.unparsed.name, "font-display")) return std.ascii.eqlIgnoreCase(std.mem.trim(u8, entry.unparsed.value, " \t\n\r\x0c"), "swap");
    return false;
}

/// Whether the declarations `text` of an element's own `style` may hide it. (It is asked of its words alone: one that says more than it has to has its style read.)
pub fn mayHideItself(text: []const u8) bool {
    if (text.len == 0) return false;
    const words = wordsOf(text);
    return words.hides or words.moves;
}

fn isKeyword(value: ?css.style_values.Value, comptime which: css.style_values.Keyword) bool {
    const its = value orelse return false;
    return its == .keyword and its.keyword == which;
}

fn isMoreThanNothing(value: ?css.style_values.Value) bool {
    return switch (value orelse return false) {
        .number => |number| number > 0,
        .integer => |number| number > 0,
        else => false,
    };
}

fn backgroundOf(value: ?css.style_values.Value) HidingNames.Background {
    const its = value orelse return .asks;
    if (its != .color) return .asks;
    return switch (its.color) {
        .rgba => |rgba| if (rgba.a != 0) .painted else .asks,
        .named => |named| if (named.rgba.a != 0) .painted else .asks,
        else => .asks,
    };
}

/// Whether the subject `compound` may be the element of `data`; `is_sure` stays true where it is for certain.
fn mayBe(data: element_data.View, compound: *const selector.CompoundSelector, is_sure: *bool) bool {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .Universal => {},
        .Type => |its| if (!std.mem.eql(u8, its.lower_name, data.name.local_name)) return false,
        .Id => |its| if (!std.ascii.eqlIgnoreCase(its.id, element_data.getAttributeValue(data, "id", null))) return false,
        .Class => |its| {
            var classes = std.mem.tokenizeAny(u8, element_data.getAttributeValue(data, "class", null), " \t\n\r\x0c");
            while (classes.next()) |class| {
                if (std.ascii.eqlIgnoreCase(class, its.class_name)) break;
            } else return false;
        },
        .Attribute => |its| {
            if (its.namespace == .none and !element_data.hasAttribute(data, its.lower_name)) return false;
            is_sure.* = false;
        },
        .PseudoClass => |pseudo| if (pseudo.kind == .Root) {
            if (!data.name.is(.html, "html")) return false;
        } else {
            is_sure.* = false;
        },
        .PseudoElement => return false,
        else => is_sure.* = false,
    };
    return true;
}

/// Each sheet of `document` and of the shadow trees in it, but for those that one of them imports.
fn eachSheet(engine: *const StyleEngine, document: *runtime.Instance, context: anytype, comptime take: fn (@TypeOf(context), *SheetRecord) Allocator.Error!void) Allocator.Error!void {
    for (engine.owners.items) |owner| try take(context, owner.record);
    if (hooks.adoptedSheetsOf(document)) |adopted| for (adopted.records.items) |record| try take(context, record);
    if (engine.rare) |rare| for (rare.adopting.values()) |ref| {
        const root = (ref.get() orelse continue).registeredInstance() orelse continue;
        if (hooks.adoptedSheetsOf(root)) |adopted| for (adopted.records.items) |record| try take(context, record);
    };
}

test "what the words of a sheet may say" {
    const cases = [_]struct { []const u8, Words }{
        .{ "", .{} },
        .{ ".a { display: flex; color: red } a:hover { opacity: 1 }", .{} },
        .{ "@media print { .a { display : NONE } }", .{ .hides = true } },
        .{ ".a{display:var(--x)}", .{ .hides = true } },
        .{ ".a{--display:none}", .{} },
        .{ ".a{visibility:visible;opacity:.5}", .{ .hides = true } },
        .{ ".a{opacity:0", .{ .hides = true } },
        .{ ".a{-webkit-animation:none;animation-name:x}", .{ .hides = true } },
        .{ ".a{transition:color 1s;background-color:red}", .{ .moves = true, .paints = true } },
        .{ "@font-face{src:url(a)}@IMPORT 'b';", .{ .fonts = true, .imports = true } },
        .{ ".a{d\\69splay:none}", everything },
        .{ ".a{display/**/:none}", everything },
        .{ ".a{all:unset}", everything },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], wordsOf(case[0]));
}
