//! A context that V8 knows by another number than the host's clients (engines/v8 inspector_context_numbers.zig; GitHub #2181): which numbers in a message are
//! a context's, and which are a page's own. Through a client: tests/devtools/speedo1_told_contexts_test.zig.
const std = @import("std");
const Numbers = @import("v8").inspector_context_numbers.Numbers;

fn expectHost(numbers: *const Numbers, message: []const u8, expected: []const u8) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    try text.appendSlice(std.testing.allocator, message);
    try numbers.toHost(std.testing.allocator, &text);
    try std.testing.expectEqualStrings(expected, text.items);
}

fn expectV8(numbers: *const Numbers, message: []const u8, expected: ?[]const u8) !void {
    const text = try numbers.toV8(std.testing.allocator, message);
    defer if (text) |t| std.testing.allocator.free(t);
    if (expected) |e| try std.testing.expectEqualStrings(e, text orelse return error.LeftAsItWas) else try std.testing.expectEqual(null, text);
}

test "a context's number is the host's wherever V8 names one, and nowhere else" {
    var numbers: Numbers = .{};
    defer numbers.deinit(std.testing.allocator);
    try expectHost(&numbers, "{\"params\":{\"executionContextId\":7}}", "{\"params\":{\"executionContextId\":7}}");
    try numbers.ensureRoom(std.testing.allocator);
    numbers.add(2, 7);
    try numbers.ensureRoom(std.testing.allocator);
    numbers.add(1234, 8);

    try expectHost(&numbers, "{\"method\":\"Runtime.executionContextCreated\",\"params\":{\"context\":{\"id\":8,\"origin\":\"\",\"auxData\":{\"id\":8}}}}", "{\"method\":\"Runtime.executionContextCreated\",\"params\":{\"context\":{\"id\":1234,\"origin\":\"\",\"auxData\":{\"id\":8}}}}");
    try expectHost(&numbers, "{\"method\":\"Runtime.executionContextDestroyed\",\"params\":{\"executionContextId\":7,\"executionContextUniqueId\":\"7.8\"}}", "{\"method\":\"Runtime.executionContextDestroyed\",\"params\":{\"executionContextId\":2,\"executionContextUniqueId\":\"7.8\"}}");
    // A page's own words, and values with the same names, stay.
    try expectHost(&numbers,
        \\{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"value":"\"executionContextId\":7,\\"},{"value":{"executionContextId":7}},7],"executionContextId":7,"timestamp":7.5}}
    ,
        \\{"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"value":"\"executionContextId\":7,\\"},{"value":{"executionContextId":7}},7],"executionContextId":2,"timestamp":7.5}}
    );
    try expectHost(&numbers,
        \\{"id":7,"result":{"result":{"type":"object","value":{"exceptionDetails":{"executionContextId":7}}},"exceptionDetails":{"exceptionId":7,"exception":{"value":{"executionContextId":7}},"executionContextId":7}}}
    ,
        \\{"id":7,"result":{"result":{"type":"object","value":{"exceptionDetails":{"executionContextId":7}}},"exceptionDetails":{"exceptionId":7,"exception":{"value":{"executionContextId":7}},"executionContextId":2}}}
    );
    // Another context's number is nobody's here.
    try expectHost(&numbers, "{\"params\":{\"executionContextId\":9}}", "{\"params\":{\"executionContextId\":9}}");
    numbers.remove(2);
    try expectHost(&numbers, "{\"params\":{\"executionContextId\":7}}", "{\"params\":{\"executionContextId\":7}}");
}

test "a client's command names a context by V8's number" {
    var numbers: Numbers = .{};
    defer numbers.deinit(std.testing.allocator);
    try numbers.ensureRoom(std.testing.allocator);
    numbers.add(2, 70);
    try expectV8(&numbers, "{\"id\":2,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"({contextId: 2})\",\"contextId\":2}}", "{\"id\":2,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"({contextId: 2})\",\"contextId\":70}}");
    try expectV8(&numbers, "{ \"params\" : { \"executionContextId\" : 2 , \"arguments\" : [ { \"value\" : 2 } ] } , \"id\" : 1 }", "{ \"params\" : { \"executionContextId\" : 70 , \"arguments\" : [ { \"value\" : 2 } ] } , \"id\" : 1 }");
    try expectV8(&numbers, "{\"id\":2,\"params\":{\"contextId\":3,\"arguments\":[{\"value\":{\"contextId\":2}}]}}", null);
    try expectV8(&numbers, "{\"id\":2,\"params\":[{\"contextId\":2}],\"contextId\":2}", null);
}
