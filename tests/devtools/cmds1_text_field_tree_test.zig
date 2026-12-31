//! What the accessibility tree says of text fields, and of an element without a role that has a description of one (GitHub #1560). Each row was asked of Chrome 160.0.8195.19 (evidence: ax.mjs); Firefox and Safari have
//! no such protocol.
//!
//! As in Chrome: a field that the page makes editable has more than one line unless it says otherwise; a text field of a script's (`role=textbox` without `contenteditable`) has its text as its value and takes one;
//! a number's field has its `aria-autocomplete`, and a field with a list of suggestions is told so; what a native field shows is in it, below a container; and a generic has no role that `aria-roledescription` could
//! describe (ARIA 1.3).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const Row = struct { []const u8, []const u8 };
const rows = [_]Row{
    // `multiline`.
    .{ "<div role=textbox contenteditable>words</div>", "textbox value=words editable=richtext settable multiline (StaticText'words' editable=richtext)" },
    .{ "<div role=textbox contenteditable aria-multiline=false>words</div>", "textbox value=words editable=richtext settable (StaticText'words' editable=richtext)" },
    .{ "<div role=textbox contenteditable=plaintext-only>w<b>o</b></div>", "textbox value=wo editable=plaintext settable multiline (StaticText'w' editable=plaintext, StaticText'o' editable=plaintext)" },
    // The value of one that a script makes editable.
    .{ "<div role=textbox tabindex=0 aria-label=name>words <img alt=picture></div>", "textbox'name' value=words  settable (StaticText'words ', image'picture')" },
    .{ "<div role=searchbox>words</div>", "searchbox value=words settable (StaticText'words')" },
    .{ "<div role=textbox aria-readonly=true>words</div>", "textbox value=words (StaticText'words')" },
    .{ "<div role=combobox tabindex=0>words <img alt=picture></div>", "combobox value=words picture (StaticText'words ', image'picture')" },
    .{ "<div role=spinbutton tabindex=0>5</div>", "spinbutton value=0 settable (StaticText'5')" },
    // `autocomplete`.
    .{ "<input type=number aria-autocomplete=list>", "spinbutton editable=plaintext settable autocomplete=list (generic editable=plaintext)" },
    .{ "<input list=l><datalist id=l></datalist>", "combobox editable=plaintext settable autocomplete=list (generic editable=plaintext)" },
    .{ "<input type=checkbox aria-autocomplete=list>", "checkbox" },
    // What a native field shows.
    .{ "<input value=hi>", "textbox value=hi editable=plaintext settable (generic editable=plaintext (StaticText'hi' editable=plaintext))" },
    .{ "<input>", "textbox editable=plaintext settable (generic editable=plaintext)" },
    .{ "<textarea>hi</textarea>", "textbox value=hi editable=plaintext settable multiline (generic editable=plaintext (StaticText'hi' editable=plaintext))" },
    .{ "<input type=password value=ab>", "textbox value=\u{2022}\u{2022} editable=plaintext settable (generic editable=plaintext (StaticText'\u{2022}\u{2022}' editable=plaintext))" },
    .{ "<input value=hi disabled>", "textbox value=hi editable=plaintext (generic (StaticText'hi'))" },
    // `roledescription`.
    .{ "<div tabindex=-1 aria-roledescription=slide>words</div>", "generic (StaticText'words')" },
    .{ "<b aria-roledescription=slide>words</b>", "generic (StaticText'words')" },
    .{ "<div role=group aria-roledescription=slide>words</div>", "group roledescription=slide (StaticText'words')" },
    .{ "<section aria-roledescription=slide>words</section>", "generic roledescription=slide (StaticText'words')" },
};

const Tree = struct {
    nodes: []const std.json.Value,

    fn node(self: Tree, id: []const u8) ?std.json.Value {
        return for (self.nodes) |one| {
            if (std.mem.eql(u8, cdp.stringAt(one, "nodeId").?, id)) break one;
        } else null;
    }

    fn property(one: std.json.Value, name: []const u8) ?std.json.Value {
        return for ((cdp.at(one, "properties") orelse return null).array.items) |p| {
            if (std.mem.eql(u8, cdp.stringAt(p, "name").?, name)) break cdp.at(p, "value.value");
        } else null;
    }

    /// `one` with what is in it, an ignored one as what is in it alone.
    fn write(self: Tree, w: *std.Io.Writer, one: std.json.Value, is_first: *bool) !void {
        const role = cdp.stringAt(one, "role.value") orelse "";
        if (std.mem.eql(u8, role, "InlineTextBox")) return;
        if (cdp.at(one, "ignored").?.bool) return self.writeChildren(w, one, is_first);
        if (!is_first.*) try w.writeAll(", ");
        is_first.* = false;
        try w.writeAll(role);
        if (cdp.stringAt(one, "name.value")) |name| if (name.len > 0) try w.print("'{s}'", .{name});
        if (cdp.at(one, "value.value")) |value| switch (value) {
            .string => |text| try w.print(" value={s}", .{text}),
            else => try w.print(" value={f}", .{std.json.fmt(value, .{})}),
        };
        for ([_][]const u8{ "editable", "settable", "autocomplete", "multiline", "roledescription" }) |name| if (property(one, name)) |value| switch (value) {
            .bool => |is| if (is) try w.print(" {s}", .{name}),
            .string => |text| try w.print(" {s}={s}", .{ name, text }),
            else => return error.TestUnexpectedResult,
        };
        var inner: std.Io.Writer.Allocating = .init(testing.allocator);
        defer inner.deinit();
        var first = true;
        try self.writeChildren(&inner.writer, one, &first);
        if (inner.written().len > 0) try w.print(" ({s})", .{inner.written()});
    }

    fn writeChildren(self: Tree, w: *std.Io.Writer, one: std.json.Value, is_first: *bool) anyerror!void {
        for ((cdp.at(one, "childIds") orelse return).array.items) |id| if (self.node(id.string)) |child| try self.write(w, child, is_first);
    }
};

test "the accessibility tree says of a text field what Chrome's says" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{.{ "/page", "<!doctype html><title>page</title><main></main>", "" }});
    defer fx.stop();
    const page = try Tab.first(&fx).opened("/page", null);
    for (rows) |row| {
        try page.run(try page.format("document.querySelector('main').innerHTML = {f}", .{std.json.fmt(row[0], .{})}));
        const nodes = cdp.at(try page.ok("Accessibility.getFullAXTree", .{}), "nodes").?.array.items;
        const tree: Tree = .{ .nodes = nodes };
        const main = for (nodes) |one| {
            if (std.mem.eql(u8, cdp.stringAt(one, "role.value") orelse "", "main")) break one;
        } else return error.TestUnexpectedResult;
        var said: std.Io.Writer.Allocating = .init(testing.allocator);
        defer said.deinit();
        var first = true;
        try tree.writeChildren(&said.writer, main, &first);
        testing.expectEqualStrings(row[1], said.written()) catch |err| {
            std.debug.print("of {s}\n", .{row[0]});
            return err;
        };
    }
}
