//! Any containment on `html` or `body` keeps the body's overflow on the body
//! (GitHub #648): CSS Contain 2 section 2, "when any containments are active
//! on either the HTML html or body elements, propagation of properties from
//! the body element to ... the viewport ... is disabled", named by CSS
//! Overflow 3 3.1.4 for `overflow`. Containment comes from `contain`, and
//! from the properties that turn it on: `content-visibility` (CSS Contain 2
//! section 4) and `container-type` (CSS Conditional 5).
//!
//! The answers are the same in Chrome 159, Firefox 161 and Safari 27.3, for
//! every row (WPT has them as reference tests:
//! css/css-contain/contain-body-overflow-001.html to -004 and
//! contain-html-overflow-001.html to -004).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(markup: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/contained.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn eval(self: Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoPage;
        return context.evaluateScriptToString(source, testing.allocator);
    }
};

/// Who scrolls the 2000px in the body, with `style` on `html`, then on
/// `body`: the viewport - the root's scroll height is all of it - or the
/// body, which leaves the root the viewport's own height.
const read =
    \\((style) => {
    \\  const root = document.documentElement, answers = [];
    \\  for (const e of [root, document.body]) {
    \\    e.setAttribute('style', style);
    \\    const height = root.scrollHeight;
    \\    answers.push(height === 2000 ? 'viewport' : height === innerHeight ? 'body' : String(height));
    \\    e.removeAttribute('style');
    \\  }
    \\  return answers.join(' ');
    \\})
;

test "any containment on html or body keeps the body's overflow off the viewport (GitHub #648)" {
    const page = try Page.open(
        \\<!doctype html><style>html, body { margin: 0 } body { height: 100px; overflow: hidden } p { margin: 0; height: 2000px }</style>
        \\<body><p></p>
    );
    defer page.close();
    const Row = struct { style: []const u8, expected: []const u8 };
    for ([_]Row{
        .{ .style = "", .expected = "viewport viewport" },
        .{ .style = "contain: layout", .expected = "body body" },
        .{ .style = "contain: paint", .expected = "body body" },
        .{ .style = "contain: size", .expected = "body body" },
        .{ .style = "contain: inline-size", .expected = "body body" },
        .{ .style = "contain: style", .expected = "body body" },
        .{ .style = "contain: strict", .expected = "body body" },
        .{ .style = "contain: content", .expected = "body body" },
        .{ .style = "content-visibility: auto", .expected = "body body" },
        .{ .style = "container-type: inline-size", .expected = "body body" },
        .{ .style = "container-type: size", .expected = "body body" },
        // No containment: a scroll-state container has none (CSS Conditional 5).
        .{ .style = "container-type: scroll-state", .expected = "viewport viewport" },
        .{ .style = "contain: none; container-type: normal; content-visibility: visible", .expected = "viewport viewport" },
    }) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "{s}('{s}')", .{ read, row.style });
        defer testing.allocator.free(source);
        const got = try page.eval(source);
        defer testing.allocator.free(got);
        testing.expectEqualStrings(row.expected, got) catch |err| {
            std.debug.print("style: '{s}'\n", .{row.style});
            return err;
        };
    }
}
