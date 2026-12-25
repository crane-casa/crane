//! ins653: a subtree that a page puts into another document - a template's contents, a frame's document - and takes back before anything is read has
//! the boxes of what is in it then. What changed in it meanwhile was told to the layout of that document, which has none, and not to the page's own:
//! the box that it had is of no use, though it stands where it stood.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const got = try (browser.current_context orelse return error.NoContext).evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("script: {s}\n", .{script});
        return err;
    };
}

const page =
    \\<!doctype html><style>body { margin: 0; font: 10px/10px sans-serif } div, p { margin: 0; display: block }</style><body><div id=host></div><p id=last>last</p>
    \\<script>
    \\globalThis.make = (html) => { host.innerHTML = '<p>first</p>' + html + '<p>end</p>'; const e = host.children[1], deep = e.querySelector('#deep'); read(); return [e, deep, e.nextSibling]; };
    \\globalThis.read = () => host.offsetHeight; globalThis.contents = document.createElement('template').content; globalThis.other = document.implementation.createHTMLDocument('');
    \\globalThis.row = (text) => { const p = document.createElement('p'); p.textContent = text; return p; };
    \\</script>
;

const three = "<div><div><div id=deep><p>one</p></div></div></div>";

/// Each makes something three deep and 10px high between two rows of 10px, takes it away and brings it back, and answers how high the three are.
const steps = [_]struct { []const u8, []const u8 }{
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.append(row('two')); next.before(e); return read();", "40" },
    .{ "const [e, deep, next] = make(three); other.body.append(e); deep.append(row('two')); next.before(e); return read();", "40" },
    .{ "const [e, deep, next] = make(three); other.adoptNode(e); deep.append(row('two')); next.before(e); return read();", "40" },
    // Its text, its style, and all of its children.
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.firstChild.firstChild.data = ''; next.before(e); return read();", "20" },
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.style.height = '50px'; next.before(e); return read();", "70" },
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.replaceChildren(); next.before(e); return read();", "20" },
    // Elsewhere, twice, with one of its children alone, and in what is new.
    .{ "const [e, deep] = make(three); contents.append(e); deep.append(row('two')); host.append(e); return read();", "40" },
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.append(row('two')); next.before(e); other.adoptNode(e); deep.append(row('three')); next.before(e); return read();", "50" },
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.append(row('two')); next.before(deep); return read();", "40" },
    .{ "const [e, deep, next] = make(three); contents.append(e); deep.append(row('two')); const d = document.createElement('div'); d.append(e); next.before(d); return read();", "40" },
    // One that had come into it just before, and comes back alone.
    .{ "const [e, deep, next] = make(three), r = host.firstChild; deep.append(r); contents.append(e); r.append(row('two')); next.before(r); return read();", "30" },
    // One with no box of its own, whose children's are its parent's.
    .{ "const [e, deep, next] = make('<div style=\"display: contents\">' + three + '</div>'); contents.append(e); deep.append(row('two')); next.before(e); return read();", "40" },
    // And one that is read while it is away.
    .{ "const [e, deep, next] = make(three); contents.append(e); const away = read(); deep.append(row('two')); next.before(e); return away + ' ' + read();", "20 40" },
};

test "a subtree that was changed in another document and came back has the boxes of what is in it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://ins653.test/" });
    for (0..2) |_| for (steps) |step| {
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ const three = '{s}'; {s} }})() + ''", .{ three, step[0] });
        defer testing.allocator.free(script);
        try expectAnswer(browser, script, step[1]);
    };
}
