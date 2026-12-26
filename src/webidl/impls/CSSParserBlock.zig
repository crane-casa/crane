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

/// The draft's comment says "[]", "{}" or "()" for the name, and no step refuses another: the page has the name that it gave.
pub fn call_constructor(instance: *runtime.Instance, name: runtime.DOMString, body: []const *runtime.Instance) !void {
    return InternalState.keep(instance, Attributes{ .name = name, .body = body });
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
    // The bracket that the name begins with, what is in the block, and the bracket that closes it.
    const brackets: []const u8 = for ([_][]const u8{ "[]", "{}", "()" }) |pair| {
        if (std.mem.startsWith(u8, name.asSlice(), pair[0..1])) break pair;
    } else "";
    if (brackets.len != 0) try text.add(brackets[0..1]);
    try text.addTokens(body.value);
    if (brackets.len != 0) try text.add(brackets[1..]);
}
