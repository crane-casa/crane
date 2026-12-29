//! SVG 2 5.6, conditional processing: whether what `requiredExtensions` and `systemLanguage` ask of the user agent and its user holds, and
//! which child of a `switch` that chooses. An element that they exclude is not drawn (dom.svg_geometry), and an animation does not play
//! (dom.smil.document_animations).
//!
//! Spec: https://svgwg.org/svg2-draft/struct.html#ConditionalProcessing

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const Hook = @import("hook.zig").Hook;
const element_data = @import("element_data.zig");
const document_animations = @import("smil/document_animations.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Instance = runtime.Instance;

/// Whether one of the languages of the user of `element`'s tab is the language tag `tag`, or begins it with a hyphen after (5.6.5).
pub const PrefersLanguage = *const fn (element: *Instance, tag: []const u8) bool;

/// Process-wide, written once at start-up (hook.zig).
var prefers_language: Hook(?PrefersLanguage) = .init(null);

/// Called by HTML, which knows the user's languages, once, at process start.
pub fn install(prefers: PrefersLanguage) void {
    prefers_language.install(prefers);
}

/// Whether the conditional processing attributes of `element`, whose data is `view`, evaluate to true. Of the extensions that `requiredExtensions` could name Crane has HTML and MathML, what stands in
/// a foreignObject, as Chrome, Firefox and Safari have, and an empty list of them is false (5.6.4); one of the tags of `systemLanguage` is to be a language of the
/// user's (5.6.5): then `asks_languages` is set, for the answer may be another with nothing changed in the document.
pub fn hold(view: anytype, element: *Instance, asks_languages: *bool) bool {
    if (view.findValue(null, "requiredExtensions")) |names| if (!hasAll(names)) return false;
    const languages = view.findValue(null, "systemLanguage") orelse return true;
    asks_languages.* = true;
    const prefers = prefers_language.get() orelse return false;
    var tags = std.mem.splitScalar(u8, languages, ',');
    while (tags.next()) |one| {
        const tag = std.mem.trim(u8, one, " \t\n\r\x0c");
        if (tag.len > 0 and prefers(element, tag)) return true;
    }
    return false;
}

fn hasAll(names: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, names, " \t\n\r\x0c");
    var any = false;
    while (it.next()) |name| {
        if (!std.mem.eql(u8, name, "http://www.w3.org/1999/xhtml") and !std.mem.eql(u8, name, "http://www.w3.org/1998/Math/MathML")) return false;
        any = true;
    }
    return any;
}

/// The child that a `switch` "processes and renders": "the first child for which these attributes evaluate to true", of those that may have
/// them - the graphics elements, an empty `defs` or a `symbol` among them, and the animation elements (SVGTests), as in Firefox. Chrome takes
/// any element of SVG: with a `title` first, a `switch` shows nothing there.
pub fn chosenOf(parent: *NodeBase, asks_languages: *bool) ?*NodeBase {
    var child = parent.firstChild();
    while (child) |one| : (child = one.next_sibling) {
        if (one.node_type != NodeBase.ELEMENT_NODE) continue;
        const element = one.registeredInstance() orelse continue;
        const tested = element.stateAs(interfaces.SVGGraphicsElement.State) != null or document_animations.stateOf(element) != null;
        if (tested and hold(element_data.of(element) orelse continue, element, asks_languages)) return one;
    }
    return null;
}
