//! The links that a picture shows as visited (Selectors 4 8.2; GitHub #2595): on a screen and on paper, and nowhere else.
//!
//! "Since it is possible for style sheet authors to abuse the :link and :visited pseudo-classes to determine which sites a user has visited without the user's consent, UAs may treat all links as
//! unvisited links or implement other measures to preserve the user's privacy while rendering visited and unvisited links differently." Crane does the second, in two halves (docs/deviations.md):
//!
//! - A link counts where it leads to the page that it is in, or to one that the same site has shown in this tab: what its own scripts know without it. Nothing of another site counts.
//! - To script, and to DevTools, every link is unvisited: the styles that the engine keeps are made so. A picture makes a second style of an element in such a link, in which :visited matches the
//!   nearest link around it and :link does not, and takes the colors alone out of it.
//!
//! A color keeps the transparency that it has in an unvisited link, as in Chrome, Firefox and Safari: a background that only `:visited` declares is not seen.
const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const css = @import("css");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const accessibility_tree = @import("accessibility_tree.zig");
const bridge = @import("instance_bridge.zig");
const browser_state = @import("browser_state.zig");
const document_origin = @import("document_origin.zig");
const element_data = @import("element_data.zig");
const layout_source = @import("layout_source.zig");
const style_engine = @import("style/engine.zig");
const held_style = @import("style/held_style.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const ComputedStyle = css.computed_style.ComputedStyle;
const HeldStyle = style_engine.HeldStyle;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;

pub const Error = style_engine.Error;

/// "A rule with :visited changes colors alone": those that Chrome, Firefox and Safari take, `fill` and `stroke` where they are a color.
const colors = [_]Longhand{
    .color,                 .background_color,    .border_top_color,        .border_right_color,        .border_bottom_color, .border_left_color, .outline_color,
    .text_decoration_color, .text_emphasis_color, ._webkit_text_fill_color, ._webkit_text_stroke_color, .caret_color,         .column_rule_color, .fill,
    .stroke,
};

/// What one picture found out; of no use to the next, for a link, a rule or the history can be another by then.
pub const Seen = struct {
    /// Goes with the picture.
    keep: Allocator,
    source: *layout_source.Source,
    pages: std.AutoHashMapUnmanaged(*Instance, Page) = .empty,
    /// The visited link that a node is in, or is; null for none.
    links: std.AutoHashMapUnmanaged(*NodeBase, ?*NodeBase) = .empty,
    /// The one that was asked of last, if it is in none: a box is asked for its style ten times and more, one after the other.
    plain: ?*const NodeBase = null,
    /// The styles in which a link is visited, and those that came of them. References, and no holds: a picture's drawings are read between two rounds of it.
    visited: std.AutoHashMapUnmanaged(Key, ?*const ComputedStyle) = .empty,
    looks: std.AutoHashMapUnmanaged(Key, Look) = .empty,

    const Key = struct { node: *NodeBase, pseudo: u64 };
    const Look = struct { of: *const ComputedStyle, is: *const ComputedStyle };

    /// For another round of the picture, and for its end: what it found is let go.
    pub fn forget(self: *Seen) void {
        var visited = self.visited.valueIterator();
        while (visited.next()) |style| if (style.*) |own| letGo(own);
        var looks = self.looks.valueIterator();
        while (looks.next()) |look| {
            letGo(look.of);
            letGo(look.is);
        }
        self.* = .{ .keep = self.keep, .source = self.source };
    }

    /// The style that the picture shows `element` with, or its pseudo-element, whose computed one is `held`: that one, but in a visited link. Takes `held`, and gives the one that it answers.
    pub fn of(self: *Seen, element: *Instance, pseudo: ?[]const u8, held: HeldStyle) Error!HeldStyle {
        errdefer held.release();
        const source = self.source;
        const node = bridge.getNodeBase(element) orelse return held;
        if (node == self.plain and pseudo == null) return held;
        // (The first letter of a block can be in a link that the block is not in.)
        const in = if (pseudo) |name| bridge.getNodeBase(source.outerOf(element, name).node) orelse node else node;
        const link = (try self.linkOf(in)) orelse {
            self.plain = in;
            return held;
        };
        const key = keyOf(node, pseudo);
        if (self.looks.get(key)) |look| if (look.of == held.style) {
            const out = held_style.hold(element.ctx, look.is);
            held.release();
            return out;
        };
        const visited = (try self.visitedStyle(source, link, element, node, pseudo)) orelse return held;
        const made = made: {
            // (Of an element in a ::first-line `held` is another than its own, and what :visited changes is of this one.)
            const own = (try source.styleAnywhere(element, pseudo)) orelse return held;
            defer own.release();
            break :made (try recolored(held.style, own.style, visited)) orelse return held;
        };
        const out = held_style.hold(element.ctx, made);
        errdefer out.release();
        const look = self.looks.getOrPut(self.keep, key) catch |err| {
            letGo(made);
            return err;
        };
        if (look.found_existing) {
            letGo(look.value_ptr.of);
            letGo(look.value_ptr.is);
        }
        @constCast(held.style).retain();
        look.value_ptr.* = .{ .of = held.style, .is = made };
        held.release();
        return out;
    }

    /// The nearest link around `node` in the flat tree, or itself, if that is visited: of a link in a link the outer one is nothing to what is in the inner one.
    fn linkOf(self: *Seen, node: *NodeBase) Error!?*NodeBase {
        var at: ?*NodeBase = node;
        const found = while (at) |one| : (at = style_engine.whatItIsIn(one)) {
            if (self.links.get(one)) |known| break known;
            if (one.node_type != NodeBase.ELEMENT_NODE) continue;
            const data = element_data.ofNode(one) orelse continue;
            if (element_data.isHyperlink(data)) break if (try self.isVisited(one)) one else null;
        } else null;
        const end = at;
        at = node;
        while (at) |one| : (at = style_engine.whatItIsIn(one)) {
            try self.links.put(self.keep, one, found);
            if (one == end) break;
        }
        return found;
    }

    fn isVisited(self: *Seen, link: *NodeBase) Error!bool {
        const document = (if (link.documentIsLive()) link.documentInstance() else null) orelse return false;
        const entry = try self.pages.getOrPut(self.keep, document);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{};
            entry.value_ptr.* = Page.of(self.keep, document) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else .{};
        }
        const page = entry.value_ptr.*;
        if (page.url.len == 0) return false;
        const url = (accessibility_tree.linkUrl(self.keep, link.instance()) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else false) orelse return false;
        if (leadsTo(url, page.url)) return true;
        const history = page.history orelse return false;
        var entries = history.entries.all();
        while (entries.next()) |shown| if (leadsTo(url, shown.url)) {
            // Both are of one site then, for they differ in no more than a fragment.
            return cookiestore.sameSite(self.keep, page.origin, shown.url) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else false;
        };
        return false;
    }

    /// The computed style of `element`, in which `link`, around it, is visited. BORROWED. Null: that of its pseudo-element, for which there is no rule.
    fn visitedStyle(self: *Seen, source: *layout_source.Source, link: *NodeBase, element: *Instance, node: *NodeBase, pseudo: ?[]const u8) Error!?*const ComputedStyle {
        const name = pseudo orelse return self.inheriting(link, node, null);
        if (style_engine.isHighlightPseudo(name)) return self.inheriting(link, node, name);
        const key = keyOf(node, name);
        if (self.visited.get(key)) |known| return known;
        const outer = source.outerOf(element, name);
        const around = bridge.getNodeBase(outer.node) orelse return null;
        const above = if (outer.pseudo) |own| above: {
            // A ::before or an ::after, or the ::first-letter's own.
            if (std.mem.eql(u8, own, name)) return null;
            break :above try self.visitedStyle(source, link, outer.node, around, own);
        } else try self.inheriting(link, around, null);
        return self.keepUnder(key, link, element, name, above orelse return null, null);
    }

    /// The style of `node`, or of its highlight `name`, which inherits from "the same highlight of its originating element's parent" (CSS Pseudo-Elements 4 3.5): from the link down, with no frame
    /// a level.
    fn inheriting(self: *Seen, link: *NodeBase, node: *NodeBase, name: ?[]const u8) Error!?*const ComputedStyle {
        if (self.visited.get(keyOf(node, name))) |known| return known;
        var down: std.ArrayList(*NodeBase) = .empty;
        defer down.deinit(self.keep);
        var at = node;
        var above: ?*const ComputedStyle = null;
        const outside: ?HeldStyle = while (true) {
            try down.append(self.keep, at);
            const around = style_engine.flatTreeParentElement(at.instance()) orelse break null;
            // held-style: released at the end, as `outside`
            if (at == link) break try style_engine.computedStyle(around, name);
            at = bridge.getNodeBase(around) orelse return null;
            if (self.visited.get(keyOf(at, name))) |known| {
                above = known;
                break null;
            }
        };
        defer if (outside) |held| held.release();
        if (outside) |held| above = held.style;
        while (down.pop()) |one| {
            const key = keyOf(one, name);
            above = if (name == null)
                try self.keepUnder(key, link, one.instance(), null, above orelse return null, null)
            else
                try self.keepUnder(key, link, one.instance(), name, (try self.inheriting(link, one, null)) orelse return null, above);
        }
        return above;
    }

    /// Makes the style that `key` is of, and has it.
    fn keepUnder(self: *Seen, key: Key, link: *NodeBase, element: *Instance, pseudo: ?[]const u8, parent: *const ComputedStyle, highlight_parent: ?*const ComputedStyle) Error!?*const ComputedStyle {
        try self.visited.ensureUnusedCapacity(self.keep, 1);
        const made = (try style_engine.visitedStyle(element, pseudo, parent, .{ .link = link, .highlight_parent = highlight_parent })) orelse {
            self.visited.putAssumeCapacityNoClobber(key, null);
            return null;
        };
        defer made.release();
        @constCast(made.style).retain();
        self.visited.putAssumeCapacityNoClobber(key, made.style);
        return made.style;
    }

    fn keyOf(node: *NodeBase, pseudo: ?[]const u8) Key {
        return .{ .node = node, .pseudo = if (pseudo) |name| std.hash.Wyhash.hash(1, name) else 0 };
    }
};

/// What a document's links are held against.
const Page = struct {
    /// Empty for one that no tab shows.
    url: []const u8 = "",
    origin: []const u8 = "",
    history: ?*@import("html_core").navigation.joint_history.JointHistory = null,

    fn of(keep: Allocator, document: *Instance) !Page {
        const window = (try interfaces.Document.get_defaultView(document)) orelse return .{};
        const shown_in = browser_state.browsingContextOf(window) orelse return .{};
        const url = try interfaces.Document.get_URL(document);
        defer document.ctx.allocator.free(url);
        const origin = try document_origin.shareable(document);
        return .{
            .url = try keep.dupe(u8, url),
            .origin = try keep.dupe(u8, if (origin) |record| record.serialized orelse "null" else "null"),
            .history = shown_in.getTop().joint_history,
        };
    }
};

/// Whether `url` leads to the page at `shown`: to the same place in it, or to the page itself, without a place.
fn leadsTo(url: []const u8, shown: []const u8) bool {
    if (std.mem.indexOfScalar(u8, url, '#') != null) return std.mem.eql(u8, url, shown);
    return std.mem.eql(u8, url, shown[0 .. std.mem.indexOfScalar(u8, shown, '#') orelse shown.len]);
}

/// `style` with the colors that `visited` has others than `own` has, or null where there are none. The caller has the reference.
fn recolored(style: *const ComputedStyle, own: *const ComputedStyle, visited: *const ComputedStyle) Allocator.Error!?*const ComputedStyle {
    // (Nobody can say what a highlight without colors of its own would have had: the system's are not in its style.)
    if (own.flags.has_own_look != visited.flags.has_own_look) return null;
    var out: ?*ComputedStyle = null;
    errdefer if (out) |made| made.release();
    for (colors) |which| {
        const before = own.get(which);
        const after = visited.get(which);
        if (before != .color or after != .color) continue;
        if (before.color == .current and after.color == .current) continue;
        const was = own.usedColor(which);
        var now = visited.usedColor(which);
        if (std.meta.eql(was, now) and before.color != .current and after.color != .current) continue;
        const made = out orelse made: {
            out = try style.clone(style.allocator);
            break :made out.?;
        };
        if (now.a == was.a and after.color != .current) {
            after.color.retain();
            try made.set(which, after);
            continue;
        }
        now.a = was.a;
        try made.set(which, .{ .color = .{ .rgba = now } });
    }
    if (own.flags.highlight_current_color != visited.flags.highlight_current_color) {
        const made = out orelse made: {
            out = try style.clone(style.allocator);
            break :made out.?;
        };
        made.flags.highlight_current_color = visited.flags.highlight_current_color;
    }
    return out;
}

fn letGo(style: *const ComputedStyle) void {
    @constCast(style).release();
}

test "a link leads to a page itself, whatever place in it was shown, and to a place where that was" {
    const t = std.testing;
    try t.expect(leadsTo("https://a.example/", "https://a.example/"));
    try t.expect(leadsTo("https://a.example/", "https://a.example/#part"));
    try t.expect(leadsTo("https://a.example/#part", "https://a.example/#part"));
    try t.expect(!leadsTo("https://a.example/#part", "https://a.example/"));
    try t.expect(!leadsTo("https://a.example/#other", "https://a.example/#part"));
    try t.expect(!leadsTo("https://a.example/b", "https://a.example/"));
}
