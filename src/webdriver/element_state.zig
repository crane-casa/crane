//! What the remote end's commands say of an element (W3C WebDriver 12.4): whether it is selected or enabled, its attributes and properties, its style,
//! its text, its name and its rectangle; and of the page, its source (13.1). `text` is an atom of Selenium's that every browser's driver runs as a
//! script in the page (chromedriver, geckodriver and safaridriver); here it reads the tree and its styles itself, so that nothing that the page has
//! changed of its own objects is in its way.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const html = @import("html");
const remote_end = @import("remote_end.zig");
const script = @import("script.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const RemoteEnd = remote_end.RemoteEnd;
const Request = remote_end.Request;
const Completion = remote_end.Completion;
const Failure = remote_end.Failure;
const forms = html.form_associated;
const TextFacts = dom.style.TextFacts;

const no_such_window: Failure = .{ .code = .no_such_window, .message = "the current browsing context is no longer open" };
const out_of_memory: Failure = .{ .code = .unknown_error, .message = "out of memory" };

pub const Asked = enum { selected, attribute, property, css, text, name, rect, enabled };

/// `asked` of the element that the request's `id` names, with `id2` for the name of an attribute, a
/// property or a style's.
pub fn state(remote: *RemoteEnd, asked: Asked, request: Request, completion: Completion) void {
    const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    const element = switch (remote.knownElement(request.id)) {
        .node => |node| node,
        .failure => |failure| return remote_end.failWith(completion, failure),
    };
    var arena_state: std.heap.ArenaAllocator = .init(remote.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const json = switch (asked) {
        .selected => bool_(isSelected(element)),
        .enabled => bool_(isEnabled(element)),
        .attribute => attribute(arena, element, request.id2),
        .property => property(remote, context.id, element, request.id2) catch |err| return remote_end.failWith(completion, script.cloneFailure(err)),
        .css => css(arena, element, request.id2),
        .text => if (textOf(arena, element)) |its| quoted(arena, its) else |err| @as(Error![]const u8, err),
        .name => qualifiedName(arena, element),
        .rect => rect(arena, element),
    } catch return remote_end.failWith(completion, out_of_memory);
    defer if (asked == .property) remote.allocator.free(json);
    remote_end.succeedWith(completion, json);
}

const Error = error{OutOfMemory};

fn bool_(its: bool) Error![]const u8 {
    return if (its) "true" else "false";
}

fn quoted(arena: Allocator, its: []const u8) Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    std.json.Stringify.encodeJsonString(its, .{}, &out.writer) catch return error.OutOfMemory;
    return out.written();
}

/// 12.4.1 step 4.
fn isSelected(element: *Instance) bool {
    if (forms.isElementNamed(element, "option")) return interfaces.HTMLOptionElement.get_selected(element) catch false;
    if (!forms.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    const kind = forms.inputType(element, &buffer);
    if (!std.mem.eql(u8, kind, "checkbox") and !std.mem.eql(u8, kind, "radio")) return false;
    return interfaces.HTMLInputElement.get_checked(element) catch false;
}

/// 12.4.8 steps 4 and 5. An option is disabled with its group and with its select too, as the web
/// platform tests have it and all three drivers do.
fn isEnabled(element: *Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    if (isXml(document)) return false;
    const in_select = forms.isElementNamed(element, "option") or forms.isElementNamed(element, "optgroup");
    if (!in_select) return !forms.isDisabledControl(element);
    if (forms.hasAttribute(element, "disabled")) return false;
    var ancestor = forms.parentOf(element);
    while (ancestor) |one| : (ancestor = forms.parentOf(one)) {
        if (forms.isElementNamed(one, "optgroup") and forms.hasAttribute(one, "disabled")) return false;
        if (forms.isSelect(one)) return !forms.isDisabled(one);
    }
    return true;
}

/// The document's type is "xml", and it is no XHTML, whose elements are HTML's.
fn isXml(document: *Instance) bool {
    var content_type = interfaces.Document.get_contentType(document) catch return false;
    defer content_type.deinit(document.ctx.allocator);
    const its = content_type.asSlice();
    return !std.mem.eql(u8, its, "text/html") and !std.mem.eql(u8, its, "application/xhtml+xml");
}

/// HTML's boolean attributes, in the order of its index of attributes. (`hidden` has states by now, and
/// every browser's driver says "true" of it, as the web platform tests have it.)
const boolean_attributes: std.StaticStringMap(void) = .initComptime(.{
    .{"allowfullscreen"}, .{"alpha"},      .{"async"},              .{"autofocus"},                .{"autoplay"},               .{"checked"},
    .{"controls"},        .{"default"},    .{"defer"},              .{"disabled"},                 .{"formnovalidate"},         .{"hidden"},
    .{"inert"},           .{"ismap"},      .{"itemscope"},          .{"loop"},                     .{"multiple"},               .{"muted"},
    .{"nomodule"},        .{"novalidate"}, .{"open"},               .{"playsinline"},              .{"readonly"},               .{"required"},
    .{"reversed"},        .{"selected"},   .{"shadowrootclonable"}, .{"shadowrootdelegatesfocus"}, .{"shadowrootserializable"},
});

/// 12.4.2 step 5.
fn attribute(arena: Allocator, element: *Instance, name: []const u8) Error![]const u8 {
    var value = (interfaces.Element.call_getAttribute(element, .initInterned(name)) catch return error.OutOfMemory) orelse return "null";
    defer value.deinit(element.ctx.allocator);
    var buffer: [32]u8 = undefined;
    if (name.len <= buffer.len and boolean_attributes.has(std.ascii.lowerString(&buffer, name))) return "\"true\"";
    return quoted(arena, value.asSlice());
}

/// 12.4.3 steps 5 and 6, as Execute Script answers for a value. OWNED by the remote end's allocator.
fn property(remote: *RemoteEnd, navigable: u64, element: *Instance, name: []const u8) script.Clone.Error![]const u8 {
    const realm = element.ctx;
    const value = engine.getProperty(realm, .{ .instance = element }, name) catch return error.JavascriptError;
    defer value.release();
    return remote.cloneJson(realm, value.borrow(), navigable) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => |other| other,
    };
}

/// 12.4.4 step 4: what getComputedStyle has for the name.
fn css(arena: Allocator, element: *Instance, name: []const u8) Error![]const u8 {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return "\"\"";
    if (isXml(document)) return "\"\"";
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return "\"\"";
    const style = interfaces.Window.call_getComputedStyle(window, element, .notPassed()) catch return error.OutOfMemory;
    const generation = runtime.SlabAllocator.generationOf(style);
    defer style.releaseIfUnwrapped(generation);
    var value = interfaces.CSSStyleDeclaration.call_getPropertyValue(style, .initInterned(name)) catch return error.OutOfMemory;
    defer value.deinit(style.ctx.allocator);
    return quoted(arena, value.asSlice());
}

/// 12.4.6 step 4.
fn qualifiedName(arena: Allocator, element: *Instance) Error![]const u8 {
    const allocator = element.ctx.allocator;
    var name = interfaces.Element.get_localName(element) catch return error.OutOfMemory;
    defer name.deinit(allocator);
    var prefix = (interfaces.Element.get_prefix(element) catch return error.OutOfMemory) orelse return quoted(arena, name.asSlice());
    defer prefix.deinit(allocator);
    return quoted(arena, try std.fmt.allocPrint(arena, "{s}:{s}", .{ prefix.asSlice(), name.asSlice() }));
}

/// 12.4.7 steps 4 to 6, "calculate the absolute position" with the window of the element's own
/// document: the rectangle is said to be in that document, and Chrome and Firefox have it so for a
/// frame's element, where the algorithm adds the page's scroll position (docs/deviations.md).
fn rect(arena: Allocator, element: *Instance) Error![]const u8 {
    const its = interfaces.Element.call_getBoundingClientRect(element) catch return error.OutOfMemory;
    const generation = runtime.SlabAllocator.generationOf(its);
    defer its.releaseIfUnwrapped(generation);
    const document = interfaces.Node.get_ownerDocument(element) catch null;
    const window = if (document) |one| interfaces.Document.get_defaultView(one) catch null else null;
    const scrolled: [2]f64 = if (window) |one| .{ interfaces.Window.get_scrollX(one) catch 0, interfaces.Window.get_scrollY(one) catch 0 } else .{ 0, 0 };
    return std.fmt.allocPrint(arena, "{{\"x\":{d},\"y\":{d},\"width\":{d},\"height\":{d}}}", .{
        (interfaces.DOMRect.get_x(its) catch 0) + scrolled[0],
        (interfaces.DOMRect.get_y(its) catch 0) + scrolled[1],
        interfaces.DOMRect.get_width(its) catch 0,
        interfaces.DOMRect.get_height(its) catch 0,
    });
}

/// Get Page Source (13.1): the document as HTML or XML has it, and where a document is not
/// well-formed, as an XMLSerializer writes it.
pub fn source(remote: *RemoteEnd, completion: Completion) void {
    const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    const document: *Instance = @ptrCast(@alignCast(context.getActiveDocument() orelse return remote_end.failWith(completion, no_such_window)));
    var arena_state: std.heap.ArenaAllocator = .init(remote.allocator);
    defer arena_state.deinit();
    const root = interfaces.Document.get_documentElement(document) catch null;
    var text = written: {
        if (root) |element| if (html.serialization.outer(element)) |its| break :written its else |_| {};
        break :written html.serialization.xml(document.ctx.allocator, document) catch return remote_end.failWith(completion, out_of_memory);
    };
    defer text.deinit(document.ctx.allocator);
    remote_end.succeedWith(completion, quoted(arena_state.allocator(), text.asSlice()) catch return remote_end.failWith(completion, out_of_memory));
}

// ------------------------------------------------------------------------------- the text of an element

/// 12.4.5 step 4: what Selenium's bot.dom.getVisibleText gives for `element` (javascript/atoms/dom.js
/// at 5d90b1dce341, Apache-2.0: THIRD_PARTY_NOTICES.md), whose steps these are. A text counts where its parent is shown; a block begins and
/// ends a line; the white space of each line is collapsed and trimmed, and a no-break space is one of
/// the answer's spaces. What it asks of boxes - that one has a size, and is not cut off by the
/// overflow of another - is not asked here.
pub fn textOf(arena: Allocator, element: *Instance) Error![]const u8 {
    var lines: Lines = .{ .arena = arena };
    try lines.starts.append(arena, 0);
    var is_shown = true;
    var ancestor = forms.flatParentOf(element);
    while (ancestor) |one| : (ancestor = forms.flatParentOf(one)) if (forms.isElement(one) and !try showsItsChildren(one)) {
        is_shown = false;
        break;
    };
    try lines.element(element, is_shown);
    return lines.joined();
}

/// Neither `display: none` nor an opacity of 0, for which no child can make up.
fn showsItsChildren(element: *Instance) Error!bool {
    const held = (dom.style.engine.computedStyle(element, null) catch return error.OutOfMemory) orelse return false;
    defer held.release();
    return showsChildrenBy(held.style);
}

fn showsChildrenBy(style: *const dom.style.css.computed_style.ComputedStyle) bool {
    const opacity = style.at(.opacity);
    if (opacity.* == .number and opacity.number == 0) return false;
    return style.at(.display).display.box != .none;
}

const Lines = struct {
    arena: Allocator,
    /// What is there so far, and where each line begins in it.
    text: std.ArrayList(u8) = .empty,
    starts: std.ArrayList(usize) = .empty,

    fn current(self: *const Lines) []const u8 {
        return self.text.items[self.starts.getLast()..];
    }

    fn begin(self: *Lines) Error!void {
        try self.starts.append(self.arena, self.text.items.len);
    }

    /// `shown`: every element around this one shows what is in it.
    fn element(self: *Lines, one: *Instance, shown: bool) Error!void {
        if (forms.isElementNamed(one, "br")) return self.begin();
        const held = (dom.style.engine.computedStyle(one, null) catch return error.OutOfMemory) orelse return;
        defer held.release();
        const facts: TextFacts = .of(held.style);
        const is_cell = forms.isElementNamed(one, "td");
        const is_block = !is_cell and !isInline(facts);
        if (is_block and !isBlank(self.current())) try self.begin();
        const is_shown = shown and showsChildrenBy(held.style);
        const around: Around = .{ .element = one, .style = held.style, .facts = facts, .shows_text = is_shown and facts.visible, .shown = is_shown };
        const root = dom.custom_elements.shadowRootOf(one) orelse one;
        try self.children(root, &around);
        const line = self.current();
        if ((is_cell or facts.isInternal(.table_cell)) and line.len != 0 and line[line.len - 1] != ' ') try self.text.append(self.arena, ' ');
        if (is_block and !isBlank(line)) try self.begin();
    }

    /// The element that a text stands in, whose style it has.
    const Around = struct {
        element: *Instance,
        style: *const dom.style.css.computed_style.ComputedStyle,
        facts: TextFacts,
        shows_text: bool,
        shown: bool,
    };

    fn children(self: *Lines, parent: *Instance, around: *const Around) Error!void {
        var child = interfaces.Node.get_firstChild(parent) catch null;
        while (child) |one| : (child = interfaces.Node.get_nextSibling(one) catch null) try self.node(one, around);
    }

    fn node(self: *Lines, one: *Instance, around: *const Around) Error!void {
        if (one.implements(interfaces.Text.State)) return if (around.shows_text) self.append(one, around);
        if (!forms.isElement(one)) return;
        if (!forms.isElementNamed(one, "slot") or !forms.rootOf(one).implements(interfaces.ShadowRoot.State)) return self.element(one, around.shown);
        // A slot has the nodes that are assigned to it, and its own where none is.
        const assigned = dom.shadow_dom_algorithms.assignedNodes(self.arena, one, false, false) catch return error.OutOfMemory;
        if (assigned.len == 0) return self.children(one, around);
        for (assigned) |its| try self.node(its, around);
    }

    fn append(self: *Lines, one: *Instance, around: *const Around) Error!void {
        const arena = self.arena;
        var data = interfaces.CharacterData.get_data(one) catch return error.OutOfMemory;
        defer data.deinit(one.ctx.allocator);
        const is_kept = around.facts.whitespace == .preserve;
        const breaks_stay = is_kept or around.facts.whitespace == .preserve_breaks;
        var text: std.ArrayList(u8) = .empty;
        const from = data.asSlice();
        var i: usize = 0;
        while (i < from.len) {
            const len = std.unicode.utf8ByteSequenceLength(from[i]) catch 1;
            const point = from[i..@min(from.len, i + len)];
            i += point.len;
            // What has no width goes first, for a zero-width space is a space too.
            if (isOneOf(point, &.{ "\u{200B}", "\u{200E}", "\u{200F}" })) continue;
            var its = point;
            if (its[0] == '\r') {
                if (i < from.len and from[i] == '\n') continue;
                its = "\n";
            }
            if (its[0] == '\n' and breaks_stay) {
                try text.append(arena, '\n');
            } else if (isOneOf(its, &.{ " ", "\n", "\t", "\x0B", "\x0C", "\u{2028}", "\u{2029}" })) {
                if (is_kept) try text.appendSlice(arena, no_break_space) else if (text.items.len == 0 or text.items[text.items.len - 1] != ' ') try text.append(arena, ' ');
            } else try text.appendSlice(arena, its);
        }
        const cased = html.inner_text.transformedText(arena, text.items, around.style, one) catch return error.OutOfMemory;
        const line = self.current();
        const is_double = line.len != 0 and line[line.len - 1] == ' ' and cased.len != 0 and cased[0] == ' ';
        try self.text.appendSlice(arena, cased[@intFromBool(is_double)..]);
    }

    fn joined(self: *Lines) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (self.starts.items, 0..) |start, n| {
            const end = if (n + 1 < self.starts.items.len) self.starts.items[n + 1] else self.text.items.len;
            if (n != 0) try out.append(self.arena, '\n');
            try out.appendSlice(self.arena, trimmed(self.text.items[start..end]));
        }
        const text = try std.mem.replaceOwned(u8, self.arena, trimmed(out.items), no_break_space, " ");
        return text;
    }
};

const no_break_space = "\u{A0}";

/// The displays that begin no line, by their names in CSS 2.
fn isInline(facts: TextFacts) bool {
    return switch (facts.box) {
        .none => true,
        .contents => false,
        .normal => facts.outer == .inline_ and (facts.inner == .flow or facts.inner == .flow_root or facts.inner == .table),
        .internal => facts.internal == .table_cell or facts.internal == .table_column or facts.internal == .table_column_group,
    };
}

fn isOneOf(point: []const u8, all: []const []const u8) bool {
    for (all) |one| if (std.mem.eql(u8, point, one)) return true;
    return false;
}

/// ECMAScript's white space (`\s`) but for the no-break space.
const spaces = [_][]const u8{ " ", "\t", "\n", "\x0B", "\x0C", "\r", "\u{1680}", "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}", "\u{2004}", "\u{2005}", "\u{2006}", "\u{2007}", "\u{2008}", "\u{2009}", "\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}", "\u{FEFF}" };

fn trimmed(text: []const u8) []const u8 {
    var its = text;
    front: while (true) {
        for (spaces) |space| if (std.mem.startsWith(u8, its, space)) {
            its = its[space.len..];
            continue :front;
        };
        break;
    }
    back: while (true) {
        for (spaces) |space| if (std.mem.endsWith(u8, its, space)) {
            its = its[0 .. its.len - space.len];
            continue :back;
        };
        break;
    }
    return its;
}

fn isBlank(text: []const u8) bool {
    var its = trimmed(text);
    while (std.mem.startsWith(u8, its, no_break_space)) its = trimmed(its[no_break_space.len..]);
    return its.len == 0;
}
