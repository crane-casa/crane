//! The ids that the inspector of one page's engine hands out are no other's (GitHub #2184): the isolate's, a context's unique id, a remote object's. Two
//! pages counted from the same number, so an object id of one named an object of the other. Chrome draws each at random (ThreadDebuggerCommonImpl::
//! generateUniqueId), and V8 answers an id of another isolate that it cannot find its context.

const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;

const Ids = struct { isolate: []const u8, context: []const u8, object: []const u8 };

/// The ids of `h`'s page, and of an object of its own that says `name`.
fn idsOf(h: *Harness, name: []const u8) !Ids {
    _ = try h.call("Runtime.enable", "{}");
    const at = try h.waitEvent("Runtime.executionContextCreated", 0);
    const isolate = try h.call("Runtime.getIsolateId", "{}");
    const made = try h.call("Runtime.evaluate", try std.fmt.allocPrint(h.arena(), "{{\"expression\":\"({{name: '{s}'}})\"}}", .{name}));
    return .{
        .isolate = isolate.object.get("id").?.string,
        .context = h.seen.items[at].value.object.get("params").?.object.get("context").?.object.get("uniqueId").?.string,
        .object = made.object.get("result").?.object.get("objectId").?.string,
    };
}

fn nameOf(h: *Harness, object: []const u8) !i64 {
    return h.sendOn(0, "Runtime.callFunctionOn", try std.fmt.allocPrint(h.arena(), "{{\"objectId\":\"{s}\",\"functionDeclaration\":\"function() {{ return this.name }}\"}}", .{object}));
}

test "two pages' engines hand out no id twice, and neither knows the other's object" {
    var first: Harness = undefined;
    try first.init(testing.allocator);
    defer first.deinit();
    var second: Harness = undefined;
    try second.init(testing.allocator);
    defer second.deinit();
    const one = try idsOf(&first, "one");
    const other = try idsOf(&second, "other");
    inline for (@typeInfo(Ids).@"struct".field_names) |id| try testing.expect(!std.mem.eql(u8, @field(one, id), @field(other, id)));

    // Each has its own, and not the other's.
    const its = try second.result(try nameOf(&second, other.object));
    try testing.expectEqualStrings("other", its.object.get("result").?.object.get("value").?.string);
    try testing.expectEqualStrings("Cannot find context with specified id", try second.errorMessage(try nameOf(&second, one.object)));
}
