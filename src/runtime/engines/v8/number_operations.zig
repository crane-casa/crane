//! The operations of an object that is a few numbers, as functions of the numbers (GitHub #1060).
//!
//! `matrix.translate(10, 20)` reads a matrix, computes six numbers and makes another matrix. The object of either is its numbers
//! (number_objects.zig), so nothing has to be made for the call but the new object: no instance for the one it is called on, none for the
//! result, no wrapper, no bracket of the generic callback. The impl has the operation as a function of the numbers, and codegen says which
//! (direct_members.zig `number_operations`; `numbers_translate` in the generated interface).
//!
//! ## What the function says of itself
//!
//! Its first parameter is what `this` is, its result what the operation makes, or what `this` is from here for one that is no [NewObject]
//! (`matrix.translateSelf()`, which returns `this`). Both are types of css.geometry that a few numbers make (`ofNumbers`, `numbers`,
//! `object_of_numbers`, `read_from`). Its other parameters are the arguments: an optional `unrestricted double`, given as a Number or not at
//! all, or another such type, given as an object of it or as an options object that is plain data (conversions.plainDictionaryArgument).
//!
//! ## An object as an argument
//!
//! Web IDL makes a matrix that is an argument a dictionary: DOMMatrixInit has 22 members, and each is read from the object by its name, in
//! the order of the specification, through the getter that the matrix inherits. That was 35,000 of the 37,000 instructions of
//! `point.matrixTransform(matrix)`, and in every browser it is most of the call. Nobody can tell that the numbers were read where they
//! are, as long as each getter is the interface's own: v8_wrapper.cpp "WHAT AN OBJECT OF NUMBERS GIVES" finds out, once for the objects of a
//! realm, and asks four words of each argument then whether that is still so.
//!
//! ## What is the generic callback's
//!
//! False from `answer`, with nothing done and nothing that a page could have seen: `this` or an argument has an instance, an argument is to
//! be converted (a string, null, an object whose reading runs a script), a page changed a getter, the result is no few numbers (a matrix in
//! three dimensions), or the realm has made none of the result's interface before.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const context_manager = @import("context_manager.zig");
const conversions = @import("conversions.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");
const number_objects = @import("number_objects.zig");
const protocol_agents = @import("protocol_agents.zig");
const string_caches = @import("string_caches.zig");

/// The name that codegen gives the function of the operation `zig_name`, `call_translate`, in its interface.
pub fn declarationName(comptime zig_name: []const u8) []const u8 {
    return "numbers_" ++ if (std.mem.startsWith(u8, zig_name, "call_")) zig_name["call_".len..] else zig_name;
}

/// Whether `Interface` has its operation `zig_name` as such a function.
pub fn has(comptime Interface: type, comptime zig_name: []const u8) bool {
    // hasdecl: codegen writes it pub into the interfaces of its list (codegen/writer.zig writeNumbers)
    return number_objects.kindOf(Interface) != 0 and @hasDecl(Interface, declarationName(zig_name));
}

/// Answer the call `info` of an operation of `Interface`'s, whose receiver V8 checked, by `operate`. `new`: it makes an object, and else
/// writes `this`. False with nothing done for a call that is the generic callback's.
pub noinline fn answer(comptime Interface: type, comptime operate: anytype, comptime new: bool, info: *const ffi.FunctionCallbackInfo) bool {
    const function = @typeInfo(@TypeOf(operate)).@"fn";
    const This = function.param_types[0].?;
    comptime std.debug.assert(std.mem.eql(u8, This.read_from, Interface.Meta.name) or (!new and std.mem.eql(u8, This.object_of_numbers, Interface.Meta.name)));
    const kind = number_objects.kindIn(layout.receiverField(info, 0));
    if (kind == 0) return false;
    const isolate = layout.isolateOf(info);
    var arguments: std.meta.ArgsTuple(@TypeOf(operate)) = undefined;
    arguments[0] = .ofNumbers(receiverNumbers(info, Interface.numbers.len));
    inline for (function.param_types[1..], 1..) |Takes, at| arguments[at] = taken(Takes.?, isolate, info, at - 1) orelse return false;
    const result = @call(.auto, operate, arguments);
    const numbers = result.numbers() orelse return false;
    if (comptime new) {
        const Made = @field(interfaces, @TypeOf(result).object_of_numbers);
        if (!number_objects.give(Made, isolate, info, realmOf(isolate, info, kind) orelse return false, &numbers)) return false;
    } else {
        inline for (numbers, 1..) |number, at| number_objects.setReceiverNumber(info, at, number);
        layout.returnReceiver(info);
    }
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    dom_algorithm.payAtReturn(isolate);
    return true;
}

/// Answer the call `info` of a static operation of `Interface`'s by `operate`: a new object of `Interface`, in the function's realm. False
/// as `answer` says.
pub noinline fn answerStatic(comptime Interface: type, comptime operate: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    const function = @typeInfo(@TypeOf(operate)).@"fn";
    const isolate = layout.isolateOf(info);
    var arguments: std.meta.ArgsTuple(@TypeOf(operate)) = undefined;
    inline for (function.param_types, 0..) |Takes, at| arguments[at] = taken(Takes.?, isolate, info, at) orelse return false;
    const result = @call(.auto, operate, arguments);
    const numbers = result.numbers() orelse return false;
    const receiver = context_manager.staticReceiver(isolate, info) orelse return false;
    if (!number_objects.give(Interface, isolate, info, receiver.ctx, &numbers)) return false;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    dom_algorithm.payAtReturn(isolate);
    return true;
}

inline fn receiverNumbers(info: *const ffi.FunctionCallbackInfo, comptime count: usize) [count]f64 {
    var numbers: [count]f64 = undefined;
    inline for (&numbers, 1..) |*number, at| number.* = number_objects.valueOf(layout.receiverField(info, at));
    return numbers;
}

/// Argument `index` of the call as the function takes it, or null: it is to be converted.
inline fn taken(comptime Takes: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) ?Takes {
    if (comptime Takes == webidl.Opt(f64)) {
        if (layout.argumentCount(info) <= index) return .{ .was_passed = false, .value = 0 };
        if (layout.smiArgument(info, index)) |integer| return .passed(@floatFromInt(integer));
        if (layout.nullishArgument(isolate, info, index) == .undefined) return .{ .was_passed = false, .value = 0 };
        return .passed(string_caches.numberArgument(info, index) orelse return null);
    }
    // A dictionary, whose members all have a value of their own: what none of them says is what a constructor makes of nothing.
    switch (layout.nullishArgument(isolate, info, index)) {
        .missing, .undefined, .null => return .ofNumbers(comptime ofNothing(Takes)),
        .other => {},
    }
    var numbers: [number_objects.most]f64 = undefined;
    const Read = @field(interfaces, Takes.read_from);
    const kind = ffi.v8_FunctionCallbackInfo_ArgumentNumbers(info, index, &numbers);
    if (kind == 0) return ofOptions(Takes, info, index);
    return if (number_objects.implements(Read, kind)) .ofNumbers(numbers[0..Read.numbers.len].*) else null;
}

/// ... of an object that is no object of numbers: what a page wrote there, `{ x: 1, y: 2 }`.
noinline fn ofOptions(comptime Takes: type, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) ?Takes {
    const Dictionary = @field(dictionaries, Takes.dictionary);
    var reads: conversions.PlainReads(Dictionary) = undefined;
    return Takes.ofDictionary(conversions.plainDictionaryArgument(Dictionary, info, index, &reads) orelse return null);
}

fn ofNothing(comptime Takes: type) [@field(interfaces, Takes.read_from).numbers.len]f64 {
    comptime {
        const given = @field(interfaces, Takes.read_from).numbers;
        var numbers: [given.len]f64 = undefined;
        for (given, &numbers) |number, *value| value.* = number[1];
        return numbers;
    }
}

/// The realm that made `this`, an object of numbers of the interface numbered `kind`; null when it has ended.
inline fn realmOf(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, kind: u16) ?runtime.Context {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    if (storage.constructors.find(number_objects.vtableOf(kind), layout.receiverObject(info))) |known| return known.realm;
    return elsewhere(isolate, info);
}

/// ... of one that a page changed, or whose realm's constructor no page has called.
noinline fn elsewhere(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) ?runtime.Context {
    return context_manager.hosted(isolate, ffi.v8_FunctionCallbackInfo_ReceiverRealm(info) orelse return null);
}

// Tests: tests/html/node650_matrices_test.zig.
