//! Implementation for CSSParserDeclaration interface
//!
//! https://wicg.github.io/css-parser-api/#cssparserdeclaration

const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const records = dom.css_parser_records;
const CSSParserDeclaration = interfaces.CSSParserDeclaration;

pub const State = CSSParserDeclaration.State;

const Attributes = struct { name: runtime.DOMString, body: []const *runtime.Instance };
pub const InternalState = dom.dictionary_event.DictionaryObject(CSSParserDeclaration, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// (The draft's constructor takes rules, and its attribute has values: it returns what the constructor was given.)
pub fn call_constructor(instance: *runtime.Instance, name: runtime.DOMString, body: webidl.Opt([]const *runtime.Instance)) !void {
    return InternalState.keep(instance, Attributes{ .name = name, .body = if (body.was_passed) body.value else &.{} });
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
    try text.add(name.asSlice());
    try text.add(":");
    try text.addPrelude(body.value);
    try text.add(";");
}
