//! The binding's own script in what V8's inspector says (engines/v8 inspector_own_script.zig; GitHub #2114): a client reads of a native function. Through a client:
//! tests/devtools/speedo1_kept_answers_test.zig.
const std = @import("std");
const testing = std.testing;
const own_script = @import("v8").inspector_own_script;

const own = "\"scriptId\":\"7\",\"url\":\"" ++ own_script.name ++ "\",\"lineNumber\":0,\"columnNumber\":211";
const native = "\"scriptId\":\"0\",\"url\":\"\",\"lineNumber\":-1,\"columnNumber\":-1";
const others = "\"scriptId\":\"77\",\"url\":\"https://page.test/\",\"lineNumber\":3,\"columnNumber\":4";

inline fn location(comptime script: []const u8) []const u8 {
    return "{\"name\":\"[[FunctionLocation]]\",\"value\":{\"type\":\"object\",\"subtype\":\"internal#location\",\"value\":{\"scriptId\":\"" ++ script ++
        "\",\"lineNumber\":0,\"columnNumber\":211},\"description\":\"Object\"}}";
}

const prototype = "{\"name\":\"[[Prototype]]\",\"value\":{\"type\":\"function\"}}";
const scopes = "{\"name\":\"[[Scopes]]\",\"value\":{\"type\":\"object\"}}";

test "a message says nothing of the script that is the binding's own" {
    const cases = [_]struct { []const u8, []const u8 }{
        // The frames of a profile.
        .{
            "{\"nodes\":[{\"id\":1,\"callFrame\":{\"functionName\":\"get data\"," ++ own ++ "},\"hitCount\":3},{\"callFrame\":{\"functionName\":\"sum\"," ++ others ++ "}},{\"callFrame\":{" ++ own ++ "}}]}",
            "{\"nodes\":[{\"id\":1,\"callFrame\":{\"functionName\":\"get data\"," ++ native ++ "},\"hitCount\":3},{\"callFrame\":{\"functionName\":\"sum\"," ++ others ++ "}},{\"callFrame\":{" ++ native ++ "}}]}",
        },
        // Where a function stands: first, in the middle, last, alone.
        .{ "[" ++ location("7") ++ "," ++ prototype ++ "," ++ scopes ++ "]", "[" ++ prototype ++ "," ++ scopes ++ "]" },
        .{ "[" ++ prototype ++ "," ++ location("7") ++ "," ++ scopes ++ "]", "[" ++ prototype ++ "," ++ scopes ++ "]" },
        .{ "[" ++ prototype ++ "," ++ location("7") ++ "]", "[" ++ prototype ++ "]" },
        .{ "[" ++ location("7") ++ "]", "[]" },
        // Another script's stay, and so does what a page says.
        .{ "[" ++ location("77") ++ "," ++ prototype ++ "]", "[" ++ location("77") ++ "," ++ prototype ++ "]" },
        .{ "{\"value\":\"\\\"scriptId\\\":\\\"7\\\",\\\"url\\\":\\\"" ++ own_script.name ++ "\\\"\"}", "{\"value\":\"\\\"scriptId\\\":\\\"7\\\",\\\"url\\\":\\\"" ++ own_script.name ++ "\\\"\"}" },
        .{ "{\"scriptId\":\"7\"}", "{\"scriptId\":\"7\"}" },
        .{ "{}", "{}" },
    };
    for (cases) |case| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, case[0]);
        own_script.hide(&text, 7);
        try testing.expectEqualStrings(case[1], text.items);
    }
}
