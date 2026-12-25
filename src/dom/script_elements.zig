//! A script element's parser-set state, as the hook the parsers reach it
//! through.
//!
//! HTML's parsers set state on the script elements they create that no IDL
//! member reaches: the parser document and force async ("in head", a start
//! tag whose tag name is "script", step 4 - "Set the element's parser
//! document to the Document, and set the element's force async to false"),
//! and, for the fragment parser, already started ("If the parser was created
//! as part of the HTML fragment parsing algorithm, then set the script
//! element's already started to true"). That state is the script element's:
//! HTMLScriptElement's and SVGScriptElement's impls each install their half
//! here, once, at process start (their installHooks). An SVG script shares
//! HTML's processing model (SVG 2 §15.2: "A script element is equivalent to
//! the script element in HTML"), and its state (html.script_element_owner).
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inhead
//!
//! lint-impls: hook for HTMLScriptElement, SVGScriptElement
const std = @import("std");
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const interfaces = @import("interfaces");

/// The interfaces of script elements.
pub const Kind = enum { html, svg };

/// What HTMLScriptElement supplies, and SVGScriptElement. Each step is a no-op
/// for an element that is not one of the interface's.
pub const Implementation = struct {
    mark_parser_inserted: *const fn (element: *runtime.Instance, parser_document: *runtime.Instance) void,
    mark_already_started: *const fn (element: *runtime.Instance) void,
    /// "Set the element's force async to false" alone: the fragment parser's
    /// Fragment scripting mode leaves the parser document null. Optional, so
    /// a host that never parses in that mode need not supply it.
    clear_force_async: ?*const fn (element: *runtime.Instance) void = null,
    /// "Set the element's intended document to" `document` - the parser's
    /// script target document, when it is not the parser's Document (a
    /// streaming parser that runs scripts). Optional, as clear_force_async.
    set_intended_document: ?*const fn (element: *runtime.Instance, document: *runtime.Instance) void = null,
    /// "Set the element's parser document to null" when it is `document`.
    /// The invariant it keeps: a script's parser document - a raw back link
    /// in node state, never counted (lint-refcount; a document and its
    /// scripts would cycle) - never names a freed Document. A Document that
    /// can go before the scripts it parsed (a streaming parser's private
    /// one) is held by an owner that holds those scripts counted
    /// (dom.node_holds) and resets each one's link through this before it
    /// lets the Document go (html.parser_script_execution's adapter, at its
    /// end). Optional.
    clear_parser_document: ?*const fn (element: *runtime.Instance, document: *runtime.Instance) void = null,
    /// The element's script text, if it is one of the interface's.
    script_text: ?*const fn (element: *runtime.Instance) ?*ScriptText = null,
    /// A prepared script's flag delays its preparation-time document.
    delays_load_event: *const fn (document: *runtime.Instance) bool,
};

/// Trusted Types 4.1.2.1: a script element's "script text" - "A string,
/// containing the body of the script to execute that was set through a
/// compliant sink. Equivalent to script's child text content. Initially an
/// empty string." Set by the parser at the script's end tag (4.1.2.6) and by
/// the Trusted Types-aware setters; "prepare the script text" (3.6) compares
/// it with the child text content. Owned.
pub const ScriptText = struct {
    allocator: ?std.mem.Allocator = null,
    value: []u8 = &.{},

    pub fn get(self: *const ScriptText) []const u8 {
        return self.value;
    }

    /// Set it to a copy of `text`.
    pub fn set(self: *ScriptText, allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}!void {
        const copy = try allocator.dupe(u8, text);
        self.deinit();
        self.* = .{ .allocator = allocator, .value = copy };
    }

    pub fn deinit(self: *ScriptText) void {
        if (self.allocator) |allocator| allocator.free(self.value);
        self.* = .{};
    }
};

/// Process-wide, written once at start-up (process_start.zig): one of each
/// kind.
var implementations: Hook(Implementations) = .init(.{});
const Implementations = struct { html: ?Implementation = null, svg: ?Implementation = null };

/// Called by an interface's installHooks, once, at process start (process_start.zig).
pub fn install(comptime kind: Kind, impl: Implementation) void {
    implementations.installField(@tagName(kind), impl);
}

/// Both, for a step that asks each.
inline fn each() [2]*const ?Implementation {
    const all = implementations.read();
    return .{ &all.html, &all.svg };
}

/// Set `element`'s parser document to `parser_document`, and its force async
/// to false. A no-op for an element that is no script element.
pub fn markParserInserted(element: *runtime.Instance, parser_document: *runtime.Instance) void {
    for (each()) |given| if (given.*) |impl| impl.mark_parser_inserted(element, parser_document);
}

/// Set `element`'s intended document to `document` ("in head", a script
/// start tag, step 3, when the parser's script target document is not its
/// Document). markParserInserted sets it to the parser document first. A
/// no-op for an element that is no script element.
pub fn setIntendedDocument(element: *runtime.Instance, document: *runtime.Instance) void {
    for (each()) |given| if (given.*) |impl| if (impl.set_intended_document) |set| set(element, document);
}

/// Set `element`'s parser document to null if it is `document` (its intended
/// document too). A no-op for an element that is no script element.
pub fn clearParserDocument(element: *runtime.Instance, document: *runtime.Instance) void {
    for (each()) |given| if (given.*) |impl| if (impl.clear_parser_document) |clear| clear(element, document);
}

/// Set `element`'s force async to false, leaving its parser document null
/// ("in head", a start tag whose tag name is "script", steps 3-4, in the
/// Fragment scripting mode). A no-op for an element that is no script element.
pub fn clearForceAsync(element: *runtime.Instance) void {
    for (each()) |given| if (given.*) |impl| if (impl.clear_force_async) |clear| clear(element);
}

/// Set `element`'s already started to true. A no-op for an element that is
/// no script element.
pub fn markAlreadyStarted(element: *runtime.Instance) void {
    for (each()) |given| if (given.*) |impl| impl.mark_already_started(element);
}

/// HTML "delaying the load event" on any prepared script element, including
/// elements removed from their document or executing off a queue.
pub fn delaysLoadEvent(document: *runtime.Instance) bool {
    for (each()) |given| if (given.*) |impl| if (impl.delays_load_event(document)) return true;
    return false;
}

/// `element`'s script text (Trusted Types 4.1.2.1), if it is an HTML or SVG
/// script element.
pub fn scriptTextOf(element: *runtime.Instance) ?*ScriptText {
    for (each()) |given| if (given.*) |impl| if (impl.script_text) |of| if (of(element)) |text| return text;
    return null;
}

/// DOM "child text content" of `element`: its Text children's data,
/// concatenated (Text includes CDATASection). OWNED by `allocator`.
pub fn childTextContent(allocator: std.mem.Allocator, element: *runtime.Instance) error{OutOfMemory}![]u8 {
    var result: std.ArrayListUnmanaged(u8) = .empty;
    errdefer result.deinit(allocator);
    var child = interfaces.Node.get_firstChild(element) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) {
        const node_type = interfaces.Node.get_nodeType(c) catch continue;
        if (node_type != interfaces.Node.get_TEXT_NODE() and node_type != interfaces.Node.get_CDATA_SECTION_NODE()) continue;
        var data = interfaces.CharacterData.get_data(c) catch continue;
        defer data.deinit(c.ctx.allocator);
        try result.appendSlice(allocator, data.asSlice());
    }
    return result.toOwnedSlice(allocator);
}

/// Trusted Types 4.1.2.6, at a script's end tag: "Set script's script text
/// value to its child text content." A no-op for an element that is no
/// script element.
pub fn setScriptTextToChildTextContent(allocator: std.mem.Allocator, element: *runtime.Instance) error{OutOfMemory}!void {
    const slot = scriptTextOf(element) orelse return;
    const text = try childTextContent(allocator, element);
    defer allocator.free(text);
    try slot.set(element.ctx.allocator, text);
}

/// Trusted Types 4.1.2.3 for the parser: set `element`'s script text value to
/// `text` (BORROWED; copied). A no-op for an element that is no script element.
pub fn setScriptText(element: *runtime.Instance, text: []const u8) error{OutOfMemory}!void {
    const slot = scriptTextOf(element) orelse return;
    try slot.set(element.ctx.allocator, text);
}

test "without an installed implementation the steps do nothing" {
    const override = implementations.overrideForTest(.{});
    defer override.restore();
    // Never dereferenced: with no implementation nothing reads them.
    var element: runtime.Instance = undefined;
    var document: runtime.Instance = undefined;
    markParserInserted(&element, &document);
    markAlreadyStarted(&element);
    try @import("std").testing.expect(scriptTextOf(&element) == null);
    try @import("std").testing.expect(!delaysLoadEvent(&document));
}
