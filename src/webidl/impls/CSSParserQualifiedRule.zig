//! Implementation for CSSParserQualifiedRule interface
//!
//! https://wicg.github.io/css-parser-api/#cssparserqualifiedrule

const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const records = dom.css_parser_records;
const CSSParserQualifiedRule = interfaces.CSSParserQualifiedRule;

pub const State = CSSParserQualifiedRule.State;

const Attributes = struct { prelude: []const typedefs.CSSToken, body: []const *runtime.Instance };
pub const InternalState = dom.dictionary_event.DictionaryObject(CSSParserQualifiedRule, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// (Its body is an array always, where the constructor may have none.)
pub fn call_constructor(instance: *runtime.Instance, prelude: []const typedefs.CSSToken, body: webidl.Opt(?[]const *runtime.Instance)) !void {
    return InternalState.keep(instance, Attributes{ .prelude = prelude, .body = (if (body.was_passed) body.value else null) orelse &.{} });
}

pub fn get_prelude(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .prelude);
}

pub fn get_body(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .body);
}

pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    return records.textOf(instance, &write);
}

fn write(instance: *runtime.Instance, text: *records.Text) !void {
    const prelude: engine.Owned = .{ .value = try InternalState.get(instance, .prelude) };
    defer prelude.release();
    const body: engine.Owned = .{ .value = try InternalState.get(instance, .body) };
    defer body.release();
    try text.addPrelude(prelude.value);
    try text.addBody(body.value);
}
