//! What a mouse source of a WebDriver client has of its own (WebDriver 15.2.3; GitHub #2548): the buttons that it holds, and where it is.

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const text =
    \\<!doctype html><title>page</title><body style="margin: 0"><button id=a style="display: block; width: 200px; height: 40px">a</button>
    \\<button id=b style="display: block; width: 200px; height: 40px">b</button>
    \\<script>
    \\said = [];
    \\for (const type of ['pointerdown', 'pointerup', 'click', 'mousemove']) addEventListener(type, e => said.push(type + ' ' + (e.target.id || e.target.localName) + ' ' + e.buttons), true);
    \\</script>
;
const pages = [_]Page{ .{ "/page", text, "" }, .{ "/next", text, "" } };

const down = "{\"type\":\"pointerDown\",\"button\":0}";
const up = "{\"type\":\"pointerUp\",\"button\":0}";

/// The actions `actions` (JSON) of the mouse `source`.
fn act(client: *Client, source: []const u8, actions: []const u8) !void {
    try client.expect("null", .POST, "/actions", try client.format("{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"{s}\",\"actions\":[{s}]}}]}}", .{ source, actions }));
}

/// A move to the element `id` of the page.
fn onto(client: *Client, id: []const u8) ![]const u8 {
    return client.format("{{\"type\":\"pointerMove\",\"x\":1,\"y\":1,\"origin\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}}", .{try client.find(try client.format("#{s}", .{id}))});
}

fn click(client: *Client, id: []const u8) !void {
    try client.expect("null", .POST, try client.format("/element/{s}/click", .{try client.find(try client.format("#{s}", .{id}))}), "{}");
}

/// What the page has heard since it was asked last.
fn heard(client: *Client, expected: []const u8) !void {
    try client.expectRun(try client.format("\"{s}\"", .{expected}), "const s = said.join(', '); said.length = 0; return s");
}

fn anew(client: *Client) !void {
    try client.expect("null", .DELETE, "/actions", "");
    try client.go("/page");
    try heard(client, "");
}

const whole_click = "mousemove b 0, pointerdown b 1, pointerup b 0, click b 0";

test "a click is one while another source holds the button, on its page and on the next one" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    for ([_]bool{ false, true }) |goes_on| {
        try anew(&client);
        try act(&client, "one", try client.format("{s},{s}", .{ try onto(&client, "a"), down }));
        try heard(&client, "mousemove a 0, pointerdown a 1");
        if (goes_on) try client.go("/next");
        for (0..2) |_| {
            try click(&client, "b");
            try heard(&client, whole_click);
        }
        // A source that is a client's own is no other than that of Element Click.
        try act(&client, "two", try client.format("{s},{s},{s}", .{ try onto(&client, "b"), down, up }));
        try heard(&client, whole_click);
        // What holds the button still lets go where it is, and that is no click. The next page knows of no press.
        try act(&client, "one", up);
        try heard(&client, if (goes_on) "" else "pointerup a 0");
    }
}

test "two sources hold the button, and each lets go where it is" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    for ([_]bool{ false, true }) |released| {
        try anew(&client);
        try act(&client, "one", try client.format("{s},{s}", .{ try onto(&client, "a"), down }));
        try act(&client, "two", try client.format("{s},{s}", .{ try onto(&client, "b"), down }));
        try heard(&client, "mousemove a 0, pointerdown a 1, mousemove b 0, pointerdown b 1");
        if (released) {
            try client.expect("null", .DELETE, "/actions", "");
            try heard(&client, "pointerup b 0, click b 0, pointerup a 0");
        } else {
            try act(&client, "two", up);
            try heard(&client, "pointerup b 0, click b 0");
            try act(&client, "one", up);
            try heard(&client, "pointerup a 0");
        }
    }
}

test "a source is where its own moves have put it, at first in the corner" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    const press = down ++ "," ++ up;
    try anew(&client);
    try click(&client, "b");
    try heard(&client, whole_click);
    try act(&client, "one", press);
    try heard(&client, "pointerdown a 1, pointerup a 0, click a 0");
    try act(&client, "one", try onto(&client, "b"));
    try click(&client, "a");
    try heard(&client, "mousemove b 0, mousemove a 0, pointerdown a 1, pointerup a 0, click a 0");
    try act(&client, "one", press);
    try heard(&client, "pointerdown b 1, pointerup b 0, click b 0");
    try act(&client, "two", press);
    try heard(&client, "pointerdown a 1, pointerup a 0, click a 0");
    // A move from where the source is.
    try act(&client, "one", "{\"type\":\"pointerMove\",\"x\":1,\"y\":1,\"origin\":\"pointer\"}," ++ press);
    try heard(&client, whole_click);
}

test "a source presses anew on a page that knows nothing of its press" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try anew(&client);
    try act(&client, "one", try client.format("{s},{s}", .{ try onto(&client, "a"), down }));
    try client.go("/next");
    try act(&client, "one", try client.format("{s},{s},{s}", .{ try onto(&client, "b"), down, up }));
    try heard(&client, whole_click);
    // ... and on its own page not: it is down.
    try anew(&client);
    try act(&client, "one", try client.format("{s},{s}", .{ try onto(&client, "a"), down }));
    try act(&client, "one", try client.format("{s},{s},{s}", .{ try onto(&client, "b"), down, up }));
    try heard(&client, "mousemove a 0, pointerdown a 1, mousemove b 1, pointerup b 0, click body 0");
}
