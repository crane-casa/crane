//! Implementation for CSSParserAtRule interface
//!
//! https://wicg.github.io/css-parser-api/#cssparseratrule

const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const records = dom.css_parser_records;
const CSSParserAtRule = interfaces.CSSParserAtRule;

pub const State = CSSParserAtRule.State;

const Attributes = struct { name: runtime.DOMString, prelude: []const typedefs.CSSToken, body: ?[]const *runtime.Instance };
pub const InternalState = dom.dictionary_event.DictionaryObject(CSSParserAtRule, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// "nullable to handle at-statements": a rule with no body, `@import "a";`, has null for it.
pub fn call_constructor(instance: *runtime.Instance, name: runtime.DOMString, prelude: []const typedefs.CSSToken, body: webidl.Opt(?[]const *runtime.Instance)) !void {
    return InternalState.keep(instance, Attributes{ .name = name, .prelude = prelude, .body = if (body.was_passed) body.value else null });
}

pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .name);
}

pub fn get_prelude(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .prelude);
}

pub fn get_body(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .body);
}

pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    return records.textOf(instance, &write);
}

fn write(instance: *runtime.Instance, text: *records.Text) !void {
    const name = try InternalState.get(instance, .name);
    const prelude: engine.Owned = .{ .value = try InternalState.get(instance, .prelude) };
    defer prelude.release();
    try text.add("@");
    try text.add(name.asSlice());
    try text.addPrelude(prelude.value);
    const body: engine.Owned = .{ .value = (try InternalState.get(instance, .body)) orelse return text.add(";") };
    defer body.release();
    try text.addBody(body.value);
}
