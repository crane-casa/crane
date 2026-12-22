//! What a getter throws while an algorithm converts its object to a
//! dictionary is reported from the getter's own line (lane str652, GitHub
//! #652).
//!
//! HTML 8.1.4.6 "extract error information" takes the line of "the position in
//! the script where the error occurred". An algorithm that converts an object
//! in its prose - canvas getContext('2d', options), element.animate(frames),
//! a stream's constructor - caught what the getter threw and threw it again,
//! and window.onerror was told the line of the call into the API instead.

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectValue(page: helpers.Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer std.testing.allocator.free(got);
    if (!std.mem.eql(u8, want, got)) std.debug.print("{s}\n  answered {s}\n", .{ source, got });
    try std.testing.expectEqualStrings(want, got);
}

/// `lineOf(member, use)`: the line window.onerror is told for a script whose
/// second line is where `member`'s getter throws, and whose fifth is `use`,
/// the call that reads it.
const setup =
    \\globalThis.lineOf = (member, use) => {
    \\  let told = 'nothing';
    \\  window.onerror = (message, source, line) => { told = message + ' ' + line; return true; };
    \\  const script = document.createElement('script');
    \\  script.textContent = '{ const object = { get ' + member + '() {\n  throw new Error("' + member + '");\n} };\n\n' + use + ';\n}';
    \\  document.body.append(script);
    \\  window.onerror = null;
    \\  return told;
    \\};
;

test "an algorithm's dictionary conversion leaves what a getter threw where it was thrown" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(setup);
            try expectValue(page, "lineOf('alpha', 'document.createElement(\"canvas\").getContext(\"2d\", object)')", "Uncaught Error: alpha 2");
            try expectValue(page, "lineOf('easing', 'document.body.animate(object, 1)')", "Uncaught Error: easing 2");
            try expectValue(page, "lineOf('offset', 'document.body.animate([object], 1)')", "Uncaught Error: offset 2");
            try expectValue(page, "lineOf('pull', 'new ReadableStream(object)')", "Uncaught Error: pull 2");
            try expectValue(page, "lineOf('write', 'new WritableStream(object)')", "Uncaught Error: write 2");
            try expectValue(page, "lineOf('flush', 'new TransformStream(object)')", "Uncaught Error: flush 2");
        }
    }.run);
}
