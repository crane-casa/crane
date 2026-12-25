//! Implementation for CSSParserFunction interface
//!
//! https://wicg.github.io/css-parser-api/#cssparserfunction

const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const records = dom.css_parser_records;
const CSSParserFunction = interfaces.CSSParserFunction;

pub const State = CSSParserFunction.State;

const Attributes = struct { name: runtime.DOMString, args: []const []const *runtime.Instance };
pub const InternalState = dom.dictionary_event.DictionaryObject(CSSParserFunction, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, name: runtime.DOMString, args: []const []const *runtime.Instance) !void {
    return InternalState.keep(instance, Attributes{ .name = name, .args = args });
}

pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .name);
}

pub fn get_args(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .args);
}

pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    return records.textOf(instance, &write);
}

fn write(instance: *runtime.Instance, text: *records.Text) !void {
    const name = try InternalState.get(instance, .name);
    const args: engine.Owned = .{ .value = try InternalState.get(instance, .args) };
    defer args.release();
    try text.add(name.asSlice());
    try text.add("(");
    try text.addArguments(args.value);
    try text.add(")");
}
