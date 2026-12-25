//! Implementation for SVGTextContentElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const infra = @import("infra");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const SVGTextContentElement = interfaces.SVGTextContentElement;

pub const State = SVGTextContentElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// SVG 2 text.html 11.13.1: textLength reflects the textLength attribute, an SVGAnimatedLength (SVG 2 types.html
/// 4.6; dom.svg_reflection.lengths_of.text_length), one object per element kept by the generated [SameObject]
/// cache.
pub fn get_textLength(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedLength.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.lengths_of.text_length,
    });
}

/// SVG 2 text.html (SVGTextContentElement): lengthAdjust reflects lengthAdjust;
/// an SVGAnimatedEnumeration over its keyword table (SVG 2 4.6.2,
/// dom.svg_enumerations.length_adjust).
pub fn get_lengthAdjust(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedEnumeration.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected_attribute = "lengthAdjust",
        .keywords = &dom.svg_enumerations.length_adjust,
    });
}

/// SVG 2 11.13.1: the methods of a text's letters. "These references are to be interpreted as an index to a UTF-16 code unit". Where each
/// letter is, dom.svg_text says, for as long as the read goes on (html.layout_reads.lettersOf); an element that is not rendered has none.
fn lettersOf(instance: *runtime.Instance) !?html.layout_reads.InText {
    return html.layout_reads.lettersOf(instance, instance.ctx.allocator);
}

/// "Find the typographic character for the character at index" of the element: "if cluster is null, then throw an IndexSizeError".
fn letterAt(asked: html.layout_reads.InText, index: u32) !dom.svg_text.Letter {
    return asked.letters.text.letters[asked.letters.at(index) orelse return error.IndexSizeError];
}

pub fn call_getNumberOfChars(instance: *runtime.Instance) anyerror!i32 {
    const asked = (try lettersOf(instance)) orelse return 0;
    defer asked.deinit();
    return std.math.lossyCast(i32, asked.letters.count());
}

pub fn call_getComputedTextLength(instance: *runtime.Instance) anyerror!f32 {
    const asked = (try lettersOf(instance)) orelse return 0;
    defer asked.deinit();
    return dom.svg_values.clampToFloat(asked.letters.lengthOf(0, asked.letters.count()) orelse 0);
}

pub fn call_getSubStringLength(instance: *runtime.Instance, charnum: u32, nchars: u32) anyerror!f32 {
    const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
    defer asked.deinit();
    return dom.svg_values.clampToFloat(asked.letters.lengthOf(charnum, nchars) orelse return error.IndexSizeError);
}

pub fn call_getStartPositionOfChar(instance: *runtime.Instance, charnum: u32) anyerror!*runtime.Instance {
    const at = at: {
        const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
        defer asked.deinit();
        const letter = try letterAt(asked, charnum);
        break :at [2]f64{ letter.x, letter.y };
    };
    return pointOf(instance, at);
}

pub fn call_getEndPositionOfChar(instance: *runtime.Instance, charnum: u32) anyerror!*runtime.Instance {
    const at = at: {
        const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
        defer asked.deinit();
        break :at (try letterAt(asked, charnum)).endOf(asked.letters.text.mode);
    };
    return pointOf(instance, at);
}

/// "Return a newly created, detached SVGPoint object".
fn pointOf(instance: *runtime.Instance, at: [2]f64) !*runtime.Instance {
    return interfaces.SVGPoint.initWith(instance.ctx.allocator, instance.ctx, .{
        .point = dom.svg_values.Point{ .x = dom.svg_values.clampToFloat(at[0]), .y = dom.svg_values.clampToFloat(at[1]) },
    });
}

/// "The rectangle that forms the tightest bounding box around quad", the letter's glyph cell.
pub fn call_getExtentOfChar(instance: *runtime.Instance, charnum: u32) anyerror!*runtime.Instance {
    var least: [2]f64 = @splat(std.math.inf(f64));
    var most: [2]f64 = @splat(-std.math.inf(f64));
    {
        const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
        defer asked.deinit();
        const letter = asked.letters.at(charnum) orelse return error.IndexSizeError;
        for (asked.letters.text.cornersOf(letter, 0)) |corner| for (&least, &most, corner) |*low, *high, side| {
            low.* = @min(low.*, side);
            high.* = @max(high.*, side);
        };
    }
    const rect = try interfaces.SVGRect.init(instance.ctx.allocator, instance.ctx);
    errdefer interfaces.SVGRect.deinit(rect);
    try interfaces.SVGRect.set_x(rect, dom.svg_values.clampToFloat(least[0]));
    try interfaces.SVGRect.set_y(rect, dom.svg_values.clampToFloat(least[1]));
    try interfaces.SVGRect.set_width(rect, dom.svg_values.clampToFloat(most[0] - least[0]));
    try interfaces.SVGRect.set_height(rect, dom.svg_values.clampToFloat(most[1] - least[1]));
    return rect;
}

pub fn call_getRotationOfChar(instance: *runtime.Instance, charnum: u32) anyerror!f32 {
    const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
    defer asked.deinit();
    return dom.svg_values.clampToFloat((try letterAt(asked, charnum)).rotation(asked.letters.text.mode));
}

pub fn call_getCharNumAtPosition(instance: *runtime.Instance, point: webidl.Opt(dictionaries.DOMPointInit)) anyerror!i32 {
    const given: dictionaries.DOMPointInit = if (point.was_passed) point.value else .{};
    const asked = (try lettersOf(instance)) orelse return -1;
    defer asked.deinit();
    return std.math.lossyCast(i32, asked.letters.under(given.x orelse 0, given.y orelse 0) orelse return -1);
}

/// "Selects a substring of the text in this element". DEPARTURE: the text throws where the end is the end of the text, or beyond it, so that
/// nothing could select the last letter; here, as in Chrome 160, Firefox 162 and WPT svg/text/scripted/selectsubstring.html, the end is as far
/// as there are letters. docs/deviations.md.
pub fn call_selectSubString(instance: *runtime.Instance, charnum: u32, nchars: u32) anyerror!void {
    const start: Boundary, const end: Boundary = between: {
        const asked = (try lettersOf(instance)) orelse return error.IndexSizeError;
        defer asked.deinit();
        const count = asked.letters.count();
        const from = Boundary.of(asked.letters, charnum, .before) orelse return error.IndexSizeError;
        const last = @min(charnum +| nchars, count);
        break :between .{ from, if (last == charnum) from else Boundary.of(asked.letters, last - 1, .behind) orelse return error.IndexSizeError };
    };
    const document = (try interfaces.Node.get_ownerDocument(instance)) orelse return;
    const selection = (try interfaces.Document.call_getSelection(document)) orelse return;
    try interfaces.Selection.call_setBaseAndExtent(selection, start.node, start.offset, end.node, end.offset);
}

/// A place in a Text node, by code units.
const Boundary = struct {
    node: *runtime.Instance,
    offset: u32,

    /// Before or behind the code unit `index` of `letters`.
    fn of(letters: dom.svg_text.Letters, index: u32, comptime side: enum { before, behind }) ?Boundary {
        const letter = letters.at(index) orelse return null;
        const text = letters.text;
        const from = text.from[letter];
        const node = text.runs[from.run].node.registeredInstance() orelse return null;
        const data = dom.character_data.dataOf(node) orelse return null;
        const into = text.units[letters.first] + index - text.units[letter];
        const before: u32 = @intCast(infra.wtf8.codeUnitLength(data[0..from.first]));
        return .{ .node = node, .offset = before + into + if (side == .behind) 1 else 0 };
    }
};
