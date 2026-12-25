//! Implementation for CSSParserBlock interface
//!
//! https://wicg.github.io/css-parser-api/#cssparserblock

const std = @import("std");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const records = dom.css_parser_records;
const CSSParserBlock = interfaces.CSSParserBlock;

pub const State = CSSParserBlock.State;

const Attributes = struct { name: runtime.DOMString, body: []const *runtime.Instance };
pub const InternalState = dom.dictionary_event.DictionaryObject(CSSParserBlock, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Its name is one of the three pairs of brackets that a block may be in (CSS Syntax 3 5.4.7).
pub fn call_constructor(instance: *runtime.Instance, name: runtime.DOMString, body: []const *runtime.Instance) !void {
    for ([_][]const u8{ "[]", "{}", "()" }) |brackets| {
        if (std.mem.eql(u8, name.asSlice(), brackets)) return InternalState.keep(instance, Attributes{ .name = name, .body = body });
    }
    return runtime.exception_text.failWith(error.TypeError, "{f} is not '[]', '{{}}' or '()'.", .{runtime.exception_text.quoted(name.asSlice())});
}

pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .name);
}

pub fn get_body(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .body);
}

pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    return records.textOf(instance, &write);
}

fn write(instance: *runtime.Instance, text: *records.Text) !void {
    const name = try InternalState.get(instance, .name);
    const body: engine.Owned = .{ .value = try InternalState.get(instance, .body) };
    defer body.release();
    try text.add(name.asSlice()[0..1]);
    try text.addTokens(body.value);
    try text.add(name.asSlice()[1..]);
}
