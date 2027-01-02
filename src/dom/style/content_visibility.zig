//! CSS Contain 2 sections 3.1 and 4: content-visibility applicability.
//! Read only native element facts and the caller's already-computed Display;
//! this module never resolves style or asks a layout host for geometry.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const css = @import("css");
const Display = css.style_values.Display;
const ComputedStyle = css.computed_style.ComputedStyle;
const node_creation = @import("../node_creation.zig");
const element_data = @import("../element_data.zig");
const document_internals = @import("../document_internals.zig");

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

/// Whether content-visibility can skip this element's contents. Its own
/// principal box remains rendered when its contents are skipped.
pub fn applies(element: *runtime.Instance, display: Display) bool {
    const names = node_creation.elementNames(element) orelse return false;
    const html = std.mem.eql(u8, names.namespace orelse "", html_namespace);
    // No element of a drawing has containment: what is in such a foreignObject is
    // seen, in Chrome 160 and Firefox 162 (GitHub #1117).
    if (!html and isInDrawing(element, names.namespace orelse "")) return false;
    // HTML Rendering 15.4.2: audio without controls generates no box,
    // including when an author supplies an otherwise eligible display.
    if (html and std.mem.eql(u8, names.local_name, "audio")) {
        const data = element_data.of(element) orelse return false;
        if (!element_data.hasAttribute(data, "controls")) return false;
    }
    if (display.canSizeContain(false)) return true;
    if (display.box != .normal or display.inner == .table) return false;
    return display.canSizeContain(replaced(element, names.local_name, names.namespace orelse ""));
}

/// Whether `element`, of that namespace, is an SVG one in another.
fn isInDrawing(element: *runtime.Instance, namespace: []const u8) bool {
    if (!std.mem.eql(u8, namespace, svg_namespace)) return false;
    const parent = (interfaces.Node.get_parentElement(element) catch null) orelse return false;
    const names = node_creation.elementNames(parent) orelse return false;
    return std.mem.eql(u8, names.namespace orelse "", svg_namespace);
}

/// CSS Contain 2 §4: whether already-computed style skips these contents,
/// `content-visibility: hidden`, so that nobody is to find them. Shared with
/// font eligibility, the focus and a search of the page: what `auto` skips
/// is there for these (4.3), and only not drawn (`skipsNow`). This reads
/// only the supplied style and native element facts; it never cascades.
pub fn contentsSkipped(element: *runtime.Instance, style: *const ComputedStyle) bool {
    return style.keyword(.content_visibility) == .hidden and applies(element, style.display());
}

/// Whether what is in `element`, whose style is `style`, has no box now: `contentsSkipped`, or it says `auto` and nobody sees it
/// (html.relevant_contents), nor has yet.
pub fn skipsNow(element: *runtime.Instance, style: *const ComputedStyle) bool {
    return switch (style.keyword(.content_visibility)) {
        .hidden => applies(element, style.display()),
        .auto => isIrrelevant(element) and applies(element, style.display()),
        else => false,
    };
}

/// Whether `element`, whose `content-visibility` says `auto`, is not relevant to the user, as far as its document was looked at: one that no layout has read yet is not.
/// (Chrome 160, Firefox 162 and Safari 27.3 have a layout before they answer for its text. Crane answers as if.)
pub fn isIrrelevant(element: *runtime.Instance) bool {
    if (@import("platform").capabilities.layout == .unsupported) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    // (Nobody comes near what is printed, or in a picture: all of it is relevant, as in Chrome 160 and Firefox 162. Safari 27.3 prints what was near the window.)
    if (@import("engine.zig").isSeenWhole(document)) return false;
    const sizes = @import("engine.zig").rememberedSizes(document) orelse return true;
    return sizes.isSkipped(@import("../layout_source.zig").nodeId(element).id);
}

/// Whether `element` is in the contents of one whose `content-visibility` says `auto` and that is not relevant to the user.
pub fn isInIrrelevant(element: *runtime.Instance) bool {
    if (@import("platform").capabilities.layout == .unsupported) return false;
    const engine = @import("engine.zig");
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    // (Without the sizes no rule and no style attribute of the document ever said `auto`: StyleEngine.noteSaid.)
    const sizes = engine.rememberedSizes(document) orelse return false;
    var at = engine.flatTreeParentElement(element);
    while (at) |around| : (at = engine.flatTreeParentElement(around)) {
        if (!sizes.isSkipped(@import("../layout_source.zig").nodeId(around).id)) continue;
        // (No layout has read it, or its style may be another one since.)
        const held = (engine.computedStyle(around, null) catch null) orelse continue;
        defer held.release();
        if (skipsNow(around, held.style)) return true;
    }
    return false;
}

/// Whether `element` is in the contents of something that skips them now, a closed details too (HTML 15.5.4), by the styles that were made last: none is made for the question. `by`: also one that skips them
/// until somebody looks there (`auto`), or `hidden` alone.
pub fn isInSkipped(element: *runtime.Instance, comptime by: By) bool {
    return isInSkippedOf(element, by, null);
}

const By = enum { any, hidden };

/// What was found of the elements around the last one that was asked for, for who asks of many that stand beside each other, as the rows of a list do, and lets no script run and
/// changes nothing in between: nothing of these skips what is in it, nor what is around them.
pub const Around = struct {
    shown: [8]*const runtime.Instance = undefined,
    len: usize = 0,

    pub fn forget(self: *Around) void {
        self.len = 0;
    }

    /// `isInSkipped` by any of them.
    pub fn skips(self: *Around, element: *runtime.Instance) bool {
        return isInSkippedOf(element, .any, self);
    }
};

fn isInSkippedOf(element: *runtime.Instance, comptime by: By, row: ?*Around) bool {
    const engine = @import("engine.zig");
    const instance_bridge = @import("../instance_bridge.zig");
    const details_contents = @import("../details_contents.zig");
    var at = element;
    var met: [8]*const runtime.Instance = undefined;
    var len: usize = 0;
    defer if (row) |last| {
        last.shown = met;
        last.len = len;
    };
    while (true) {
        if (instance_bridge.getNodeBase(at)) |node| if (node.parent_node) |parent| if (details_contents.skips(parent, node)) {
            len = 0;
            return true;
        };
        at = engine.flatTreeParentElement(at) orelse return false;
        if (row) |last| for (last.shown[0..last.len], 0..) |known, i| if (known == at) {
            // (What is around that is known too.)
            const more = @min(last.len - i, met.len - len);
            @memcpy(met[len..][0..more], last.shown[i..][0..more]);
            len += more;
            return false;
        };
        if (row != null and len != met.len) {
            met[len] = at;
            len += 1;
        }
        const state = @import("element_style.zig").existingOf(at) orelse continue;
        const cached = state.cached orelse continue;
        if (by == .hidden and cached.style.keyword(.content_visibility) != .hidden) continue;
        if (skipsNow(at, cached.style)) {
            len = 0;
            return true;
        }
    }
}

/// Whether `element` is a replaced one: an atomic box on a line too, so that containment has its effect on it there (CSS Contain 2 2).
pub fn isReplaced(element: *runtime.Instance) bool {
    const names = node_creation.elementNames(element) orelse return false;
    return replaced(element, names.local_name, names.namespace orelse "");
}

fn replaced(element: *runtime.Instance, local_name: []const u8, namespace: []const u8) bool {
    if (std.mem.eql(u8, namespace, html_namespace)) {
        // HTML Rendering 15.4.1/.2: img (an HTML img is always the image
        // owner's element, so this is what asking it answered), canvas,
        // embed, iframe and video.
        inline for (.{ "img", "canvas", "embed", "iframe", "video" }) |name| {
            if (std.mem.eql(u8, local_name, name)) return true;
        }
        if (std.mem.eql(u8, local_name, "audio")) {
            const data = element_data.of(element) orelse return false;
            return element_data.hasAttribute(data, "controls");
        }
        if (std.mem.eql(u8, local_name, "input")) {
            const data = element_data.of(element) orelse return false;
            return std.ascii.eqlIgnoreCase(element_data.getAttributeValue(data, "type", null), "image");
        }
        // object can represent fallback content. Its representation is not
        // exposed by an existing hook; keep today's non-atomic classification
        // until that owner supplies the fact (row 118 Q12 follow-up).
        return false;
    }
    if (!std.mem.eql(u8, namespace, svg_namespace) or !std.mem.eql(u8, local_name, "svg")) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    if (document_internals.getDocumentType(document) != .html) return false;
    const parent = (interfaces.Node.get_parentElement(element) catch null) orelse return true;
    const names = node_creation.elementNames(parent) orelse return false;
    // An outer SVG embedded in HTML is replaced; a nested SVG remains an
    // SVG graphics container. No viewport size is needed for this decision.
    return !std.mem.eql(u8, names.namespace orelse "", svg_namespace);
}
