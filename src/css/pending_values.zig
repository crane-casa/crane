//! Values 5 Appendix A: a pending-substitution value. A declaration whose
//! value contains an arbitrary substitution function (var(), env(),
//! random-item(), substitution.zig) is valid at parse time and is stored as
//! this: its original text and component value tree, shared by every
//! longhand a shorthand sets, and substituted at computed-value time - then
//! parsed with the property's grammar ("replace substitution functions in a
//! property"). A custom property's value with such a function is one too,
//! with no grammar to parse against.
//!
//! The declaration's source survives; no resolver or DOM does. WebKit
//! StyleSubstitutionResolver supplies the selected-branch design; Blink's
//! CSSPendingSubstitutionValue the shorthand sharing.
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const tokens = @import("tokenizer.zig");
const properties = @import("properties.zig");
const resources = @import("resource_values.zig");
const substitution = @import("substitution.zig");
const custom_mod = @import("custom_properties.zig");
const owned_room = @import("owned_room.zig");
const Room = owned_room.Room;
const Allocator = std.mem.Allocator;
const Node = substitution.Node;
const NamespaceMap = @import("namespace_map.zig").NamespaceMap;

const CapturedUrl = struct { raw: []const u8, resolved: ?[]const u8 };

/// Resolves a url() substituted into a value against the CONSUMING
/// declaration's base URL (CSS Variables 1 §2.1: a relative URL in a custom
/// property resolves where var() substitutes it; Blink parses substituted
/// tokens with the consuming value's parser context). Supplied by the DOM;
/// borrowed for the cascade call.
pub const BaseUrlResolver = struct {
    context: *const anyopaque,
    resolve: *const fn (context: *const anyopaque, allocator: Allocator, base: []const u8, url: []const u8) ?[]u8,
};

pub const Pending = struct {
    refs: std.atomic.Value(u32) = .init(1),
    allocator: Allocator,
    /// The text's and the tree's memory: its first bytes stand behind this, in
    /// one block.
    arena: Room,
    /// The declaration's property; null for a custom property's value.
    property: ?properties.Property,
    /// The original text (rules.zig keeps the source segment).
    text: []const u8 = "",
    /// The tree of `text`; empty for a `reference`, whose tree `tree` makes.
    nodes: []const Node = &.{},
    /// `text` is `var(--x)` and nothing else (`isReference`).
    reference: bool = false,
    /// What this comes out as is kept (`Kept`): its functions are var() alone,
    /// so it hangs on nothing of the element but the texts of the custom
    /// properties that it names, and it is no user agent sheet's, which every
    /// thread reads and nobody writes.
    keeps: bool = false,
    /// It came out as something once. What one element asks for alone, as a
    /// style attribute's, is not kept: the second time is.
    came_out: bool = false,
    /// The hash of a `reference`'s name, 0 before it was asked.
    name_hash: u32 = 0,
    kept: ?*Kept = null,
    /// Debug: how often its functions were replaced and what came of it was
    /// parsed, for a test.
    times: if (builtin.mode == .debug) u32 else void = if (builtin.mode == .debug) 0 else {},
    quirks: bool,
    /// SVG2 §4.2: a presentation attribute's value re-parses in that mode.
    svg_presentation: bool,
    source: ?*resources.ResourceSource,
    /// The declaring sheet's namespace prefixes (attr()), retained; null for
    /// a declaration outside a sheet, and for every declaration until Codex
    /// row 122 fills ParseOptions.namespaces.
    namespaces: ?*NamespaceMap,
    urls: []const CapturedUrl = &.{},
    had_resolver: bool,
    /// A UA style sheet's declaration whose whole value is one
    /// -internal-auto-base(): both arguments parsed when the sheet is built
    /// (AutoBase). Null for every other value.
    auto_base: ?AutoBase = null,
    /// `makeImmortal` ran: the arguments' text values are uncounted, and
    /// the last reference frees them.
    immortal: bool = false,
    /// The arbitrary substitution functions the value names anywhere - in
    /// its arguments and fallbacks too - so what substituting it may read
    /// is known without walking `nodes` (GH #426: the custom-property store
    /// cache admits a value that names only var() and env()).
    functions: std.EnumSet(substitution.Id) = .empty,

    /// HTML 15.5.16's base-appearance switch, `-internal-auto-base(<native>,
    /// <base>)`, as the WHOLE value of a UA declaration (every one in
    /// html.css): each argument parsed with the property's grammar once,
    /// when the sheet is built, so the cascade picks one by the element's
    /// base appearance without substituting or parsing (lane forms1 b2: the
    /// substitution path cost 200 selects x8.8). WebKit's design: a
    /// CSSSubstitutionValue whose whole value is one -internal-auto-base()
    /// is a "simple reference" (CSSSubstitutionValue::cacheSimpleReference),
    /// and Style::SubstitutionResolver::trySimpleSubstitution reuses its
    /// parsed value keyed by isBaseAppearance(). Crane parses both arguments
    /// up front instead of caching the last one: the UA sheet is immortal
    /// and read by every thread, so nothing in it may be written after it
    /// is built. An argument with another substitution function in it
    /// (html.css's attr()) is itself a pending value, substituted when the
    /// cascade reaches it - what substituting the chosen argument does.
    pub const AutoBase = struct {
        /// The longhands each argument sets: [0] the first (native or
        /// primitive appearance), [1] the second (base appearance). Null for
        /// an argument the property's grammar rejects: substituting it
        /// would be invalid at computed-value time (Values 5 "replace
        /// substitution functions in a property", step 3).
        arguments: [2]?[]const properties.Assignment,

        /// What the argument for `base` assigns to `longhand` (a longhand
        /// of the declaration's property), borrowed; `unset` for a rejected
        /// argument, as an invalid substitution's outcome is.
        pub fn select(self: *const AutoBase, base: bool, longhand: properties.Longhand) properties.Assigned {
            const assignments = self.arguments[@intFromBool(base)] orelse return .{ .css_wide = .unset };
            for (assignments) |a| if (a.longhand == longhand) return a.value;
            return .{ .css_wide = .unset };
        }
    };

    /// The pending value of `text` for `property` (null for a custom
    /// property), or null when the value is invalid at parse time: not a
    /// <declaration-value>, or a function whose arguments do not match its
    /// argument grammar.
    pub fn create(options: properties.ParseOptions, property: ?properties.Property, text: []const u8) Allocator.Error!?*Pending {
        const reference = !options.user_agent and isReference(text);
        // A node for each part of the text at the most, and lists that grow.
        const nodes_room: usize = if (reference) 0 else usual_nodes * @sizeOf(Node);
        const self, const room = try Room.create(Pending, options.allocator, text.len + nodes_room);
        self.* = .{
            .allocator = options.allocator,
            .arena = room,
            .property = property,
            .quirks = options.quirks or options.quirks_in_references,
            .svg_presentation = options.svg_presentation,
            .source = options.resource_source,
            .namespaces = options.namespaces,
            .had_resolver = options.url_resolver != null,
        };
        if (self.source) |source| source.ref();
        if (self.namespaces) |map| map.retain();
        var success = false;
        defer if (!success) self.unref();
        const arena = self.arena.allocator();
        if (reference) {
            self.text = try arena.dupe(u8, text);
            self.functions = .initOne(.@"var");
            self.reference = true;
            self.keeps = true;
            if (builtin.mode == .debug) try checkReference(options.allocator, self.text);
            success = true;
            return self;
        }
        // A text of plain bytes has no comment, no string and no url in it: what
        // follows reads its tokens once.
        const plain = options.plainOf(text) != null;
        const original = if (plain) std.mem.trim(u8, text, " \t\n\r\x0c") else substitution.originalText(text);
        if (builtin.mode == .debug) invariant.assert(std.mem.eql(u8, original, substitution.originalText(text)), @src());
        self.text = try arena.dupe(u8, original);
        // A UA sheet's declaration also has -internal-auto-base() (substitution.user_agent_table).
        const table = if (options.user_agent) substitution.user_agent_table else substitution.default_table;
        self.nodes = substitution.parseWith(arena, self.text, substitution.max_nodes, table) catch |err| switch (err) {
            error.Invalid, error.Unavailable => return null,
            error.OutOfMemory => return error.OutOfMemory,
        };
        collectFunctions(self.nodes, &self.functions);
        self.keeps = !options.user_agent and self.functions.eql(.initOne(.@"var"));
        // Capture possible URL strings while the original resolver is alive.
        // An image-set string can become a URL only AFTER substitution, so
        // capture strings too; none is exposed as a resource before selection.
        var captured: std.ArrayList(CapturedUrl) = .empty;
        var tokenizer = tokens.Tokenizer.init(self.text);
        while (!plain) {
            const token = tokenizer.next();
            if (token.token_type == .eof) break;
            const encoded = switch (token.token_type) {
                .url => token.value,
                .string => token.stringContents(),
                else => continue,
            };
            const raw = try tokens.decode(arena, encoded);
            const resolved = if (options.url_resolver) |resolver|
                resolver.resolve(resolver.context, arena, raw)
            else
                null;
            try captured.append(arena, .{ .raw = raw, .resolved = resolved });
        }
        self.urls = try captured.toOwnedSlice(arena);
        if (options.user_agent) if (property) |p| {
            self.auto_base = try parseAutoBase(options, p, self.nodes, arena);
        };
        success = true;
        return self;
    }

    /// `var(--x, 4px)`: the function, what it is given, and a list for each step.
    const usual_nodes = 4;

    /// Whether `text` is `var(--x)` and nothing else, in lower case: nearly every
    /// value with a function that is replaced. Its tree is known without its tokens.
    fn isReference(text: []const u8) bool {
        const opening = "var(";
        if (text.len < opening.len + "--x)".len or !std.mem.startsWith(u8, text, opening ++ "--") or text[text.len - 1] != ')') return false;
        return tokens.isPlainName(text[opening.len .. text.len - 1]);
    }

    /// The name in `text`, an `isReference`.
    fn referred(text: []const u8) []const u8 {
        return text[4 .. text.len - 1];
    }

    /// The tree of `text`, an `isReference`, in `nodes`.
    fn referenceIn(nodes: *[2]Node, text: []const u8) []const Node {
        nodes[1] = .{ .kind = .ident, .raw = referred(text), .value = referred(text) };
        nodes[0] = .{ .kind = .function, .raw = text[0..4], .value = text[0..3], .children = nodes[1..], .close = ')', .close_raw = text[text.len - 1 ..], .function = .@"var" };
        return nodes[0..1];
    }

    /// The tree of the text, in `room` if it is not kept.
    pub fn tree(self: *const Pending, room: *[2]Node) []const Node {
        return if (self.reference) referenceIn(room, self.text) else self.nodes;
    }

    /// Debug: `referenceIn` is the tree that the tokens of `text` make. In memory of its
    /// own where that is enough: a test that counts a page's allocations sees none.
    fn checkReference(general: Allocator, text: []const u8) Allocator.Error!void {
        var pair: [2]Node = undefined;
        const nodes = referenceIn(&pair, text);
        var memory: [4096]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&memory, general);
        var room = std.heap.ArenaAllocator.init(first.allocator());
        defer room.deinit();
        const parsed = substitution.parseWith(room.allocator(), text, substitution.max_nodes, substitution.default_table) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid, error.Unavailable => invariant.fail(@src(), "a reference to a custom property read at one look is no value"),
        };
        if (!sameTree(nodes, parsed)) invariant.fail(@src(), "a reference to a custom property read at one look is not what its tokens make");
    }

    fn sameTree(a: []const Node, b: []const Node) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| {
            if (x.kind != y.kind or x.close != y.close or x.function != y.function or x.item_index != y.item_index or x.taint != y.taint) return false;
            if (!std.mem.eql(u8, x.raw, y.raw) or !std.mem.eql(u8, x.value, y.value) or !std.mem.eql(u8, x.close_raw, y.close_raw)) return false;
            if (!sameTree(x.children, y.children)) return false;
        }
        return true;
    }

    fn collectFunctions(nodes: []const Node, into: *std.EnumSet(substitution.Id)) void {
        for (nodes) |node| {
            if (node.function) |id| into.insert(id);
            collectFunctions(node.children, into);
        }
    }

    /// AutoBase for `nodes`, or null when they are not one
    /// -internal-auto-base(), alone. Its arguments as substitution would
    /// give them (each one's own text; a {}-wrapped one unwrapped, Values 5
    /// §3.1.1), parsed with the declaration's options. The argument lists
    /// live in `arena`; their values are the Pending's, released by unref.
    fn parseAutoBase(options: properties.ParseOptions, property: properties.Property, nodes: []const Node, arena: Allocator) Allocator.Error!?AutoBase {
        const value = substitution.trim(nodes);
        if (value.len != 1 or value[0].function != .internal_auto_base) return null;
        // A spread's arguments are known only after substitution.
        if (substitution.hasSpread(value[0].children)) return null;
        const arguments = substitution.arguments(arena, .internal_auto_base, value[0].children, .parse) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // The parse above checked the argument grammar already.
            error.Invalid, error.Unavailable => return null,
        };
        var result: AutoBase = .{ .arguments = .{ null, null } };
        errdefer for (result.arguments) |list| {
            const assignments = list orelse continue;
            for (assignments) |a| a.value.release();
        };
        var argument_options = options;
        argument_options.closes_at_eof = false;
        for (arguments, 0..) |argument, index| {
            const text = (try substitution.render(arena, argument)).text;
            var assignments: std.ArrayList(properties.Assignment) = .empty;
            defer assignments.deinit(options.allocator);
            if (!try properties.parseDeclaration(argument_options, property, text, &assignments)) continue;
            result.arguments[index] = arena.dupe(properties.Assignment, assignments.items) catch |err| {
                for (assignments.items) |a| a.value.release();
                return err;
            };
        }
        return result;
    }

    /// Make the text values the arguments hold uncounted (the UA sheet's
    /// policy, ua_sheet.makeImmortal: a computed style that copies one on
    /// any thread touches no count). The last unref frees them.
    pub fn makeImmortal(self: *Pending) void {
        const auto_base = self.auto_base orelse return;
        self.immortal = true;
        for (auto_base.arguments) |list| {
            const assignments = list orelse continue;
            for (assignments) |a| if (immortalText(a)) |t| t.makeImmortal();
        }
    }

    fn releaseAutoBase(self: *Pending) void {
        const auto_base = self.auto_base orelse return;
        // Every value first (an immortal text's count is not touched), then
        // each immortal text once: a shorthand's longhands may share one
        // value (ua_sheet.destroyContents frees a block's the same way).
        for (auto_base.arguments) |list| {
            const assignments = list orelse continue;
            for (assignments) |a| a.value.release();
        }
        if (!self.immortal) return;
        for (auto_base.arguments, 0..) |list, index| {
            const assignments = list orelse continue;
            for (assignments, 0..) |a, at| {
                const text = immortalText(a) orelse continue;
                if (!sharedEarlier(auto_base, index, at, text)) text.destroyImmortal();
            }
        }
    }

    fn immortalText(a: properties.Assignment) ?*@import("style_values.zig").SharedText {
        if (a.value != .value) return null;
        return a.value.value.sharedText();
    }

    /// Whether an assignment before arguments[index][at] holds `text`.
    fn sharedEarlier(auto_base: AutoBase, index: usize, at: usize, text: *@import("style_values.zig").SharedText) bool {
        for (auto_base.arguments[0 .. index + 1], 0..) |list, i| {
            const assignments = list orelse continue;
            const end = if (i == index) at else assignments.len;
            for (assignments[0..end]) |b| if (immortalText(b)) |t| if (t == text) return true;
        }
        return false;
    }

    pub fn ref(self: *Pending) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }
    pub fn unref(self: *Pending) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.kept) |kept| kept.unref(self.allocator);
        self.releaseAutoBase();
        if (self.source) |source| source.unref();
        if (self.namespaces) |map| map.release();
        self.arena.destroy(Pending, self);
    }
    pub fn eql(self: *const Pending, other: *const Pending) bool {
        if (self == other) return true;
        if (!std.mem.eql(u8, self.text, other.text)) return false;
        if (self.property == null or other.property == null) return self.property == null and other.property == null;
        return std.meta.eql(self.property.?, other.property.?);
    }

    fn propertyName(self: *const Pending) []const u8 {
        return switch (self.property orelse return "") {
            .longhand => |l| l.name(),
            .shorthand => |s| s.name(),
        };
    }

    /// Q88's three outcomes are distinct: missing input skips a candidate;
    /// invalid substitution remains the winning declaration, as unset.
    /// Values 5 "replace substitution functions in a property": substitute
    /// (1, 2: a guaranteed-invalid result is invalid at computed-value
    /// time), then parse the result with the property's grammar (3: failure
    /// is invalid at computed-value time). The assignments are the
    /// caller's (Outcome.deinit).
    pub fn resolve(self: *const Pending, allocator: Allocator, host: substitution.Host, url_resolver: ?BaseUrlResolver) Allocator.Error!Outcome {
        var scratch: owned_room.Scratch(4096) = .init();
        var arena = std.heap.ArenaAllocator.init(scratch.over(allocator));
        defer arena.deinit();
        const rendered = self.substituteIn(arena.allocator(), host, self.propertyName()) catch |err| switch (err) {
            error.Invalid => return .invalid,
            error.Unavailable => return .unavailable,
            error.OutOfMemory => return error.OutOfMemory,
        };
        return self.parse(allocator, rendered.text, rendered.taint, url_resolver);
    }

    /// The text with its functions replaced, `property` the one that it is
    /// for; all of it in `arena`.
    fn substituteIn(self: *const Pending, arena: Allocator, host: substitution.Host, property: []const u8) substitution.Error!substitution.Rendered {
        var pair: [2]Node = undefined;
        return substitution.substituteAndRender(arena, self.tree(&pair), host, .{ .property = property, .namespaces = self.namespaces, .quirks = self.quirks });
    }

    /// Step 3 of "replace substitution functions in a property": `text`, what
    /// the first two made of this declaration's value, parsed with its
    /// property's grammar.
    pub fn parse(self: *const Pending, allocator: Allocator, text: []const u8, taint: []const substitution.TaintRange, url_resolver: ?BaseUrlResolver) Allocator.Error!Outcome {
        const property = self.property orelse return .invalid;
        var urls: UrlContext = .{ .pending = self, .fallback = url_resolver };
        // The normal numeric ordinal scope is built here, AFTER selection.
        const options = properties.ParseOptions{
            .allocator = allocator,
            .quirks = self.quirks,
            // (What is put in is of a style sheet, where a length has its unit: Chrome 160 and Firefox 162, where Safari 27.3 takes a number in standards mode too. WPT svg/styling/
            // css-var-on-length-attributes-02.svg, -04.svg and -quirk.html.)
            .svg_presentation = self.svg_presentation and self.quirks,
            .resource_source = self.source,
            .url_resolver = if (self.had_resolver or url_resolver != null) .{ .context = &urls, .resolve = UrlContext.resolve } else null,
            .tainted_ranges = taint,
        };
        // Appendix A: what substitution gives is fully substituted. Text that
        // still names a function (a host's environment value, say) does not
        // pend again: the value is invalid at computed-value time.
        const shorthand = switch (property) {
            .shorthand => |s| s,
            .longhand => |l| {
                const value = try properties.parseLonghandDeclaration(options, l, text) orelse return .invalid;
                if (value != .value or value.value != .pending) return .{ .one = value };
                value.release();
                return .invalid;
            },
        };
        // Its longhands, as nearly every one sets them: each once.
        var assignments: std.ArrayList(properties.Assignment) = try .initCapacity(allocator, shorthand.longhands().len);
        errdefer releaseAll(allocator, &assignments);
        if (!try properties.parseDeclaration(options, property, text, &assignments)) {
            releaseAll(allocator, &assignments);
            return .invalid;
        }
        for (assignments.items) |a| if (a.value == .value and a.value.value == .pending) {
            releaseAll(allocator, &assignments);
            return .invalid;
        };
        return .{ .resolved = try assignments.toOwnedSlice(allocator) };
    }

    fn releaseAll(allocator: Allocator, assignments: *std.ArrayList(properties.Assignment)) void {
        for (assignments.items) |a| a.value.release();
        assignments.deinit(allocator);
        assignments.* = .empty;
    }

    /// A custom property's value substituted (CSS Variables 1 §2: "specified
    /// value with variables substituted, or the guaranteed-invalid value"):
    /// one reference, the caller's, to its text, or the guaranteed-invalid value.
    pub fn substituteCustom(self: *const Pending, allocator: Allocator, host: substitution.Host, name: []const u8) Allocator.Error!Outcome {
        var scratch: owned_room.Scratch(4096) = .init();
        var arena = std.heap.ArenaAllocator.init(scratch.over(allocator));
        defer arena.deinit();
        const rendered = self.substituteIn(arena.allocator(), host, name) catch |err| switch (err) {
            error.Invalid => return .invalid,
            error.Unavailable => return .unavailable,
            error.OutOfMemory => return error.OutOfMemory,
        };
        const text: *custom_mod.Text = try .ofValue(allocator, rendered.text);
        errdefer text.release();
        text.taint = try allocator.dupe(substitution.TaintRange, rendered.taint);
        return .{ .text = text };
    }

    /// What the functions of a value that `keeps` leave of it, read from the texts of the
    /// custom properties that it names without a tree of their tokens:
    /// `given.customText(name, hash)` gives each, null for the guaranteed-invalid value.
    ///
    /// What `substitution.substituteAndRender` makes of it: a var() gives way to a text
    /// that stands as it is written (`Text.standsAsWritten`), and where a space, a comma or
    /// a block's end is on both sides of it no token runs into another. `.at_length` is for
    /// whatever else there is, and for what `room` cannot hold: another way is to be gone.
    pub fn compose(self: *Pending, given: anytype, room: []u8) Allocator.Error!Composed {
        if (self.reference) {
            const name = referred(self.text);
            if (self.name_hash == 0) self.name_hash = custom_mod.nameHash(name);
            const text = try given.customText(name, self.name_hash) orelse return .invalid;
            return if (try text.standsAsWritten()) .{ .same = text } else .at_length;
        }
        var composer: Composer = .{ .room = room };
        return switch (try composer.list(self.nodes, given, 0)) {
            .done => .{ .text = room[0..composer.len] },
            .invalid => .invalid,
            .at_length => .at_length,
        };
    }

    pub const Composed = union(enum) {
        /// The text of the custom property that a `reference` names, borrowed.
        same: *custom_mod.Text,
        /// In the caller's room.
        text: []const u8,
        invalid,
        at_length,
    };

    const Composer = struct {
        room: []u8,
        len: usize = 0,

        const State = enum { done, invalid, at_length };
        /// A deeper value goes the other way, which counts how deep it is.
        const max_depth = 16;

        fn put(self: *Composer, text: []const u8) State {
            if (self.room.len - self.len < text.len) return .at_length;
            @memcpy(self.room[self.len..][0..text.len], text);
            self.len += text.len;
            return .done;
        }

        /// `Resolver.walk`: what follows an invalid var() is asked all the same, what
        /// follows a block with an invalid one in it is not.
        fn list(self: *Composer, nodes: []const Node, given: anytype, depth: usize) Allocator.Error!State {
            if (depth == max_depth) return .at_length;
            var state: State = .done;
            for (nodes, 0..) |*node, i| {
                if (node.function != null) {
                    if ((i != 0 and !apart(&nodes[i - 1])) or (i + 1 < nodes.len and !standsOff(&nodes[i + 1]))) return .at_length;
                    switch (try self.variable(node, given, depth)) {
                        .done => {},
                        .invalid => state = .invalid,
                        .at_length => return .at_length,
                    }
                    continue;
                }
                if (self.put(node.raw) == .at_length) return .at_length;
                const close = node.close orelse continue;
                const inner = try self.list(node.children, given, depth + 1);
                if (inner != .done) return inner;
                if (self.put(if (node.close_raw.len != 0) node.close_raw else &.{close}) == .at_length) return .at_length;
            }
            return state;
        }

        /// CSS Variables 1 §3, "replace a var() function" (substitution.replaceVar).
        fn variable(self: *Composer, node: *const Node, given: anytype, depth: usize) Allocator.Error!State {
            const arguments = substitution.afterFirstComma(node.children);
            const first = substitution.trim(arguments.first);
            // A name in braces, one that a function gives, one with an escape in it.
            if (first.len != 1 or first[0].kind != .ident or !tokens.isDecoded(first[0].value)) return .at_length;
            const name = first[0].value;
            if (!custom_mod.isName(name)) return .at_length;
            if (try given.customText(name, custom_mod.nameHash(name))) |text| {
                return if (try text.standsAsWritten()) self.put(text.bytes) else .at_length;
            }
            const fallback = substitution.nonStrictFreeForm(arguments.rest orelse return .invalid) catch return .at_length;
            return self.list(fallback, given, depth + 1);
        }

        /// Whether nothing that follows `node` can run into its last token.
        fn apart(node: *const Node) bool {
            return (node.close != null and node.function == null) or standsOff(node);
        }

        fn standsOff(node: *const Node) bool {
            return node.kind == .whitespace or node.kind == .comma;
        }
    };

    /// Keep `outcome`, which this value `came_out` as for what `asked` has, in place of what it kept:
    /// for the next element, and one reference for the caller, who gives up `outcome` for it.
    pub fn keep(self: *Pending, asked: []const Kept.Asked, resolves: bool, outcome: Outcome) Allocator.Error!*Kept {
        var into: ?*Kept = null;
        if (self.kept) |old| {
            self.kept = null;
            // Written over where nobody reads it and it has the room.
            if (old.refs == 1 and old.count == asked.len) into = old else old.unref(self.allocator);
        }
        const kept = into orelse (try Kept.Block.create(self.allocator, asked.len))[0];
        for (asked) |*one| if (one.text) |text| text.retain();
        if (into) |old| old.letGo(self.allocator);
        kept.* = .{ .refs = 2, .count = @intCast(asked.len), .resolves = resolves, .outcome = outcome };
        @memcpy(kept.asked(), asked);
        self.kept = kept;
        return kept;
    }

    /// A registered custom property's substituted value (`text`, from
    /// substituteCustom) parsed against its syntax with this declaration's
    /// URL context - its own url()s as resolved at parse time, a url()
    /// substitution brought in against its base - as `resolve` parses a
    /// longhand's (Properties and Values API 1 §2.4). Null when the syntax
    /// does not match.
    pub fn parseSyntax(self: *const Pending, allocator: Allocator, definition: *const @import("syntax_definitions.zig").Definition, text: []const u8, taint: []const substitution.TaintRange, url_resolver: ?BaseUrlResolver, random_scope: ?*const @import("random_values.zig").ParseScope) Allocator.Error!?@import("syntax_values.zig").Value {
        var urls: UrlContext = .{ .pending = self, .fallback = url_resolver };
        return definition.parseValue(.{
            .allocator = allocator,
            .quirks = self.quirks,
            .resource_source = self.source,
            .tainted_ranges = taint,
            .random_scope = random_scope,
            .url_resolver = if (self.had_resolver or url_resolver != null) .{ .context = &urls, .resolve = UrlContext.resolve } else null,
        }, text);
    }

    const UrlContext = struct {
        pending: *const Pending,
        fallback: ?BaseUrlResolver,

        fn resolve(raw_context: *const anyopaque, allocator: Allocator, raw: []const u8) ?[]u8 {
            const self: *const UrlContext = @ptrCast(@alignCast(raw_context));
            // A url() of the declaration's own text: the one captured at parse
            // time, while its resolver was alive.
            for (self.pending.urls) |entry| if (std.mem.eql(u8, raw, entry.raw)) {
                return allocator.dupe(u8, entry.resolved orelse return null) catch null;
            };
            // A url() substitution brought in: the consuming declaration's base.
            const fallback = self.fallback orelse return null;
            const source = self.pending.source orelse return null;
            return fallback.resolve(fallback.context, allocator, source.base_url, raw);
        }
    };
};

/// What a value with var() in it came out as, and the custom properties that it asked for with the texts that it was given: an element
/// that gives it the same takes what is here, with nothing replaced or parsed (GitHub #1066).
///
/// The stylesheets of today write nearly every declaration so - `color: var(--fg)` - and a rule's was substituted and parsed for each
/// element that has a cascade of its own, 8,000 to 20,000 instructions each. WebKit keeps the last one in the value too
/// (Style::SubstitutionResolver::tryCachedVarSubstitution, with CSSVariableData::m_cache's dependency data); Blink
/// (StyleCascade::ResolveSubstitutions) and Gecko (substitute_variables) parse again for each element, and keep a shorthand's longhands for
/// the one cascade.
pub const Kept = struct {
    /// The value's own, and one for each cascade that reads `outcome`.
    refs: u32,
    count: u32,
    /// Whether the cascade could resolve a url() that a custom property brought in.
    resolves: bool,
    outcome: Outcome,

    pub const Asked = struct {
        /// A part of the value's own text.
        name: []const u8,
        hash: u32,
        /// A reference; null for the guaranteed-invalid value.
        text: ?*custom_mod.Text,
    };

    const Block = owned_room.WithItems(Kept, Asked);

    pub fn asked(self: *Kept) []Asked {
        return Block.itemsOf(self, self.count);
    }

    fn letGo(self: *Kept, allocator: Allocator) void {
        for (self.asked()) |*one| if (one.text) |text| text.release();
        self.outcome.deinit(allocator);
    }

    pub fn unref(self: *Kept, allocator: Allocator) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        self.letGo(allocator);
        Block.destroy(allocator, self, self.count);
    }
};

pub const Outcome = union(enum) {
    /// The longhand that the declaration is of.
    one: properties.Assigned,
    /// The longhands of a shorthand.
    resolved: []properties.Assignment,
    /// A custom property's text, one reference.
    text: *custom_mod.Text,
    unavailable,
    invalid,

    pub fn deinit(self: Outcome, allocator: Allocator) void {
        switch (self) {
            .one => |value| value.release(),
            .resolved => |all| {
                for (all) |a| a.value.release();
                allocator.free(all);
            },
            .text => |text| text.release(),
            .unavailable, .invalid => {},
        }
    }

    /// Debug: whether the two say the same.
    pub fn same(a: Outcome, b: Outcome) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        switch (a) {
            .one => |value| return sameAssigned(value, b.one),
            .resolved => |all| {
                if (all.len != b.resolved.len) return false;
                for (all, b.resolved) |x, y| if (x.longhand != y.longhand or !sameAssigned(x.value, y.value)) return false;
                return true;
            },
            .text => |text| return text.eql(b.text),
            .unavailable, .invalid => return true,
        }
    }

    fn sameAssigned(a: properties.Assigned, b: properties.Assigned) bool {
        if (a != .value or b != .value) return a == .css_wide and b == .css_wide and a.css_wide == b.css_wide;
        return a.value.eql(b.value) and a.value.resourcesEql(b.value);
    }
};
