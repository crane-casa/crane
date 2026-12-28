//! A remembered password (Fetch, HTTP-network-or-cache fetch steps 8.21.2 and 15) goes to its server until that refuses it.

const std = @import("std");
const testing = std.testing;
const NetworkContext = @import("fetch").network.NetworkContext;
const by_hand = @import("asked_by_hand.zig");
const Asked = by_hand.Asked;

const allocator = testing.allocator;

test "a remembered password that its server refuses is not sent again" {
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{});
    var one: Asked = undefined;
    try one.begin(&context);
    defer one.end();
    try one.sends("Authorization", null);
    try one.answer(by_hand.servers_challenge, .auth);
    try one.give("a", "1");
    try one.sends("Authorization", "Basic YTox");
    try one.answer(.{ .status = 200 }, .done);
    // It is remembered, until the server takes it no longer.
    var two: Asked = undefined;
    try two.begin(&context);
    defer two.end();
    var late: Asked = undefined;
    try late.begin(&context);
    defer late.end();
    try two.sends("Authorization", "Basic YTox");
    try two.answer(by_hand.servers_challenge, .auth);
    try testing.expect(try two.job.resumeAuth(.default) == .done);
    var three: Asked = undefined;
    try three.begin(&context);
    defer three.end();
    try three.sends("Authorization", null);
    // A new one is given, and an older request's answer does not take it away.
    try three.answer(by_hand.servers_challenge, .auth);
    try three.give("b", "2");
    try three.answer(.{ .status = 200 }, .done);
    try late.sends("Authorization", "Basic YTox");
    try late.answer(by_hand.servers_challenge, .auth);
    try testing.expect(try late.job.resumeAuth(.default) == .done);
    var four: Asked = undefined;
    try four.begin(&context);
    defer four.end();
    try four.sends("Authorization", "Basic Yjoy");
    try four.answer(.{ .status = 200 }, .done);
}
