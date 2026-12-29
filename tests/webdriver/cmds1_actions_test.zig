//! What Perform Actions refuses, and what its keys type (GitHub #2084).

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{.{ "/page", "<!doctype html><title>page</title><input id=text><script>addEventListener('keydown', e => keys.push(e.key + ' ' + e.code)); keys = []</script>", "" }};

/// One source of `kind` with the actions `actions` (JSON).
fn perform(client: *Client, kind: []const u8, actions: []const u8) ![]const u8 {
    return client.say(.POST, "/actions", try client.format("{{\"actions\":[{{\"type\":\"{s}\",\"id\":\"{s}\",\"actions\":[{s}]}}]}}", .{ kind, kind, actions }));
}

test "an action whose parts are missing, are null or are too large is refused" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][3][]const u8{
        .{ "null", "pointer", "{\"type\":\"pointerMove\",\"x\":1.5,\"y\":1}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerMove\",\"x\":null,\"y\":1}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerMove\",\"x\":1}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerMove\",\"x\":1,\"y\":1,\"origin\":null}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerMove\",\"x\":1,\"y\":1,\"duration\":null}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerDown\"}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerUp\",\"button\":null}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerDown\",\"button\":0,\"width\":null}" },
        .{ "invalid argument", "pointer", "{\"type\":\"pointerDown\",\"button\":0,\"tiltX\":null}" },
        .{ "invalid argument", "wheel", "{\"type\":\"scroll\",\"x\":9007199254740992,\"y\":0,\"deltaX\":0,\"deltaY\":1}" },
        .{ "invalid argument", "wheel", "{\"type\":\"scroll\",\"x\":0,\"y\":0,\"deltaX\":null,\"deltaY\":1}" },
        .{ "invalid argument", "key", "{\"type\":\"keyDown\",\"value\":\"ab\"}" },
        .{ "invalid argument", "key", "{\"type\":\"keyDown\",\"value\":\"\"}" },
        // The window has 800 by 600 at least.
        .{ "move target out of bounds", "pointer", "{\"type\":\"pointerMove\",\"x\":-1,\"y\":1}" },
        .{ "move target out of bounds", "pointer", "{\"type\":\"pointerMove\",\"x\":1,\"y\":100000}" },
        .{ "move target out of bounds", "pointer", "{\"type\":\"pointerMove\",\"x\":5,\"y\":5},{\"type\":\"pointerMove\",\"x\":-6,\"y\":0,\"origin\":\"pointer\"}" },
    }) |one| {
        errdefer std.debug.print("{s} {s}\n", .{ one[1], one[2] });
        try testing.expectEqualStrings(one[0], try perform(&client, one[1], one[2]));
    }
    try client.expect("invalid argument", .POST, "/actions", "{\"actions\":[{\"type\":\"pointer\",\"id\":\"p\",\"parameters\":null,\"actions\":[]}]}");
}

test "a key types its second letter while Shift is held, and a letter of several code points is one key" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    _ = try client.run("document.getElementById('text').focus()");
    // The key goes up behind Shift, and is up then.
    const down = "{{\"type\":\"keyDown\",\"value\":\"{s}\"}}";
    const up = "{{\"type\":\"keyUp\",\"value\":\"{s}\"}}";
    try testing.expectEqualStrings("null", try perform(&client, "key", try client.format(down ++ "," ++ up ++ "," ++ down ++ "," ++ down ++ "," ++ up ++ "," ++ up ++ "," ++ down ++ "," ++ up, .{ "b", "b", "\\uE008", "c", "\\uE008", "c", "c", "c" })));
    try testing.expectEqualStrings("null", try perform(&client, "key", try client.format(down ++ "," ++ down ++ "," ++ up ++ "," ++ down ++ "," ++ up ++ "," ++ up, .{ "\\uE050", "1", "1", "\u{e9}", "\u{e9}", "\\uE050" })));
    try testing.expectEqualStrings("null", try perform(&client, "key", try client.format(down ++ "," ++ up, .{ "\u{1112}\u{1161}\u{11ab}", "\u{1112}\u{1161}\u{11ab}" })));
    try client.expectRun("\"bCc!\u{e9}\u{1112}\u{1161}\u{11ab}\"", "return document.getElementById('text').value");
    try client.expectRun("[\"b KeyB\",\"Shift ShiftLeft\",\"C KeyC\",\"c KeyC\",\"Shift ShiftRight\",\"! Digit1\",\"\u{e9} \",\"\u{1112}\u{1161}\u{11ab} \"]", "return keys");
}
