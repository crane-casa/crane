//! An attribute whose getter returns its object's State's field is generated whole (codegen field_attributes.zig): the getter
//! and the direct member, with nothing asked of the impl; for WebIDL's `inherit attribute`, its parent's of both.

const std = @import("std");
const codegen = @import("codegen");
const types = codegen.types;
const writer = codegen.writer;
const testing = std.testing;

fn render(definer: []const u8, attrs: []const types.Attribute) !std.Io.Writer.Allocating {
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer buffer.deinit();
    try writer.writeDelegateFunctions(&buffer.writer, "BoxImpl", null, attrs, &.{}, &.{}, .{ .definer = definer });
    return buffer;
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

test "a field attribute's getter and direct member read the State, and the impl has neither" {
    const attrs = [_]types.Attribute{
        .{ .name = "clientX", .idlType = .{ .type = "long" }, .readonly = true },
        .{ .name = "ctrlKey", .idlType = .{ .type = "boolean" }, .readonly = true },
        // No field attribute: the impl's.
        .{ .name = "another", .idlType = .{ .type = "EventTarget", .nullable = true }, .readonly = true },
    };
    var buffer = try render("MouseEvent", &attrs);
    defer buffer.deinit();
    const out = buffer.written();
    try testing.expect(contains(out, "    pub fn get_clientX(instance: *runtime.Instance) anyerror!i32 {\n        return instance.getState(State).own.clientX;\n    }\n"));
    try testing.expect(contains(out, "    pub inline fn direct_clientX(state: *const State) i32 {\n        return state.own.clientX;\n    }\n"));
    try testing.expect(contains(out, "    pub inline fn direct_ctrlKey(state: *const State) bool {\n        return state.own.ctrlKey;\n    }\n"));
    try testing.expect(!contains(out, "BoxImpl.get_clientX") and !contains(out, "BoxImpl.direct_clientX"));
    try testing.expect(contains(out, "return try BoxImpl.get_another(instance);"));
    try testing.expect(!contains(out, "direct_another"));
}

test "an inherited field attribute is its parent's, and keeps its own setter" {
    const attrs = [_]types.Attribute{.{ .name = "x", .idlType = .{ .type = "unrestricted double" } }};
    var buffer = try render("DOMRect", &attrs);
    defer buffer.deinit();
    const out = buffer.written();
    try testing.expect(contains(out, "        return try DOMRectReadOnly.get_x(instance);\n"));
    try testing.expect(contains(out, "    pub inline fn direct_x(state: *const State) f64 {\n        return DOMRectReadOnly.direct_x(&state.base);\n    }\n"));
    try testing.expect(contains(out, "try BoxImpl.set_x(instance, value);"));
}

test "another interface's attribute of the same name is its impl's" {
    const attrs = [_]types.Attribute{.{ .name = "clientX", .idlType = .{ .type = "double" }, .readonly = true }};
    var buffer = try render("Touch", &attrs);
    defer buffer.deinit();
    try testing.expect(contains(buffer.written(), "return try BoxImpl.get_clientX(instance);"));
    try testing.expect(!contains(buffer.written(), "direct_clientX"));
}
