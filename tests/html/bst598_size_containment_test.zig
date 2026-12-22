//! Which boxes are sized without their contents (CSS Contain 2 3.1 and 3.2;
//! GitHub #789): `contain`'s size and inline-size, and a size query
//! container's - `container-type: size` and `inline-size` "applies ... size
//! containment" (CSS Conditional 5 5.1) - on every box but a table, an
//! internal table box and an inline one, where the containment "has no
//! effect".
//!
//! The table is what Chrome 159, Firefox 161 and Safari 27.3 answer, one
//! 70x30 child in a 300px block, but for one row that only Chrome parses
//! (marked). A cell and a row are compared by height alone: the emulated
//! layout has no table layout, and gives either its container's width.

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
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/size-containment.html" });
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

const Row = struct { style: []const u8, size: []const u8 };

const rows = [_]Row{
    .{ .style = "container-type: size", .size = "300x0" },
    .{ .style = "container-type: inline-size", .size = "300x30" },
    .{ .style = "display: inline-block; container-type: inline-size", .size = "0x30" },
    .{ .style = "display: inline-block; container-type: size", .size = "0x0" },
    .{ .style = "float: left; container-type: inline-size", .size = "0x30" },
    .{ .style = "display: inline-block; container-type: scroll-state", .size = "70x30" },
    // Chrome's: Firefox and Safari do not parse scroll-state yet.
    .{ .style = "display: inline-block; container-type: size scroll-state", .size = "0x0" },
    .{ .style = "display: inline-block; contain: inline-size; container-type: size", .size = "0x0" },
    .{ .style = "display: inline-block; contain: size; container-type: inline-size", .size = "0x0" },
    .{ .style = "display: inline-block; container-type: size; contain-intrinsic-size: 40px 20px", .size = "40x20" },
    .{ .style = "display: inline-block; contain: size", .size = "0x0" },
    .{ .style = "display: flex; contain: size", .size = "300x0" },
    // Boxes size containment has no effect on.
    .{ .style = "display: table; contain: size", .size = "70x30" },
    .{ .style = "display: table; container-type: size", .size = "70x30" },
    .{ .style = "display: inline-table; contain: size", .size = "70x30" },
    .{ .style = "display: inline-table; container-type: inline-size", .size = "70x30" },
    .{ .style = "display: table-cell; contain: size", .size = "x30" },
    .{ .style = "display: table-cell; container-type: size", .size = "x30" },
    .{ .style = "display: table-row; contain: size", .size = "x30" },
    // A caption is no internal table box.
    .{ .style = "display: table-caption; contain: size", .size = "x0" },
};

test "a query container and a contained box are sized without their contents, a table and its boxes with them (GitHub #789)" {
    const page = try Page.open("<!doctype html><style>body { margin: 0 } #w { width: 300px } i { display: block; width: 70px; height: 30px }</style><div id=w></div>");
    defer page.close();
    var failed: usize = 0;
    for (rows) |row| {
        const source = try std.fmt.allocPrint(testing.allocator,
            \\(() => {{ w.innerHTML = '<div style="{s}"><i></i></div>'; const r = w.firstChild.getBoundingClientRect(); return {s} + 'x' + r.height; }})()
        , .{ row.style, if (row.size[0] == 'x') "''" else "r.width" });
        defer testing.allocator.free(source);
        const got = try page.eval(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, row.size)) continue;
        std.debug.print("style: '{s}': {s}, expected {s}\n", .{ row.style, got, row.size });
        failed += 1;
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

test "a box that becomes a size query container, or stops being one, is laid out again (GitHub #789)" {
    const page = try Page.open("<!doctype html><style>body { margin: 0 } i { display: block; width: 70px; height: 30px }</style><div id=w style='display: inline-block'><i></i></div><p id=after style='margin: 0'>x</p>");
    defer page.close();
    for ([_]Row{ .{ .style = "", .size = "70x30" }, .{ .style = "size", .size = "0x0" }, .{ .style = "inline-size", .size = "0x30" }, .{ .style = "normal", .size = "70x30" } }) |step| {
        const source = try std.fmt.allocPrint(testing.allocator, "w.style.containerType = '{s}'; w.offsetWidth + 'x' + w.offsetHeight", .{step.style});
        defer testing.allocator.free(source);
        const got = try page.eval(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step.size, got);
    }
}
