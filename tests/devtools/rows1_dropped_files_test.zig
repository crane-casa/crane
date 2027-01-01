//! Files and directories that are dropped on a page (File and Directory Entries API; GitHub #273), as a client drops them with
//! Input.dispatchDragEvent: DataTransferItem's webkitGetAsEntry(), a file input's webkitEntries, and what the entries give, in one process and with a
//! process for each page.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{
    "/page",
    \\<!doctype html><title>page</title><style>body { margin: 0 } #here, #input { display: block; width: 200px; height: 100px }</style>
    \\<div id=here></div><input id=input type=file multiple>
    \\<script>
    \\const named = f => new Promise((yes, no) => f(yes, no)).catch(e => e.name);
    \\const all = async reader => { const out = []; for (;;) { const some = await new Promise((yes, no) => reader.readEntries(yes, no)); if (!some.length) return out; out.push(...some) } };
    \\const tree = async entry => { const f = entry.isFile ? await new Promise((yes, no) => entry.file(yes, no)) : null; return [entry.fullPath + (f ? ' ' + f.name + ' ' + f.size + ' ' + f.type + f.webkitRelativePath + ' ' + await f.text() : ''), ...(f ? [] : (await Promise.all((await all(entry.createReader())).map(tree))).flat())] };
    \\const drops = [];
    \\here.ondragover = e => { e.preventDefault(); drops.push('over ' + e.dataTransfer.items[0].webkitGetAsEntry()) };
    \\here.ondrop = e => { e.preventDefault(); globalThis.files = [...e.dataTransfer.files]; globalThis.entries = [...e.dataTransfer.items].map(i => i.webkitGetAsEntry()); globalThis.item = e.dataTransfer.items[0] };
    \\</script>
    ,
    "",
}};

fn drop(tab: Tab, x: f64, y: f64, files: []const []const u8) !void {
    for ([_][]const u8{ "dragEnter", "dragOver", "drop" }) |step| {
        _ = try tab.ok("Input.dispatchDragEvent", .{ .type = step, .x = x, .y = y, .data = .{ .items = [_]u32{}, .files = files, .dragOperationsMask = 1 } });
    }
}

test "a page goes through the directories that are dropped on it, and reads what is in them" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(testing.io, "top/sub/empty");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "top/a.txt", .data = "one" });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "top/sub/b.txt", .data = "two" });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "single.html", .data = "three" });
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const top = try std.fs.path.join(testing.allocator, &.{ base, "top" });
        defer testing.allocator.free(top);
        const single = try std.fs.path.join(testing.allocator, &.{ base, "single.html" });
        defer testing.allocator.free(single);

        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        try drop(tab, 50, 50, &.{ top, single });
        // Before the drop a page sees none of it, and after it the item is nobody's.
        try tab.expect("over null,true", "[...new Set(drops), item.webkitGetAsEntry() === null].join()");
        try tab.expect("top 0,single.html 5", "files.map(f => f.name + ' ' + f.size).join()");
        try tab.expect("/top,/top/a.txt a.txt 3 text/plain one,/top/sub,/top/sub/b.txt b.txt 3 text/plain two,/top/sub/empty", "tree(entries[0]).then(all => all.join())");
        try tab.expect("/single.html single.html 5 text/html three", "tree(entries[1]).then(all => all.join())");
        try tab.expect("true true  / top,single.html", "all(entries[1].filesystem.root.createReader()).then(a => [entries[0].filesystem === entries[1].filesystem, entries[0].filesystem.name.length > 9, entries[0].filesystem.root.name, entries[0].filesystem.root.fullPath, a.map(e => e.name)].join(' '))");
        // A path, and what is none.
        try tab.expect("/top/sub/b.txt /top/a.txt /top/sub /top", "(async () => { const d = entries[0], got = async (...a) => (await named((y, n) => d[a[0]](a[1], {}, y, n))).fullPath; return [await got('getFile', 'sub/b.txt'), await got('getFile', './sub/../a.txt'), await got('getDirectory', '/top/sub/'), await got('getDirectory')].join(' ') })()");
        try tab.expect("NotFoundError TypeMismatchError TypeMismatchError TypeMismatchError SecurityError", "(async () => { const d = entries[0], got = async (m, path, o = {}) => named((y, n) => d[m](path, o, y, n)); return [await got('getFile', 'none'), await got('getFile', 'sub'), await got('getDirectory', 'a.txt'), await got('getFile', 'a\\\\b'), await got('getFile', 'a.txt', { create: true })].join(' ') })()");
        try tab.expect("/top /", "(async () => { const d = entries[0], up = e => named(y => e.getParent(y)); const s = await named(y => d.getDirectory('sub', {}, y)); return [(await up(s)).fullPath, (await up(await up(d))).fullPath].join(' ') })()");
        // What has changed since is not read.
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "top/a.txt", .data = "another" });
        try tab.expect("NotReadableError", "named((y, n) => entries[0].getFile('a.txt', {}, e => e.file(f => f.text().then(y, n)), n))");

        // On an input, whose selection it is.
        try tab.expect("true 0", "[Object.isFrozen(input.webkitEntries), input.webkitEntries.length].join(' ')");
        try drop(tab, 50, 150, &.{ top, single });
        try tab.expect("/top true,/single.html false", "input.webkitEntries.map(e => e.fullPath + ' ' + e.isDirectory).join()");
        try tab.expect("/top/sub/b.txt", "named((y, n) => input.webkitEntries[0].getFile('sub/b.txt', {}, y, n)).then(e => e.fullPath)");
        // And what a chooser gives: the directory that was chosen, of files that say where they are in it.
        try tab.expect("yes", "input.webkitdirectory = true, 'yes'");
        const root = cdp.at(try tab.ok("DOM.getDocument", .{}), "root.nodeId").?.integer;
        const input = cdp.at(try tab.ok("DOM.querySelector", .{ .nodeId = root, .selector = "#input" }), "nodeId").?.integer;
        _ = try tab.ok("DOM.setFileInputFiles", .{ .nodeId = input, .files = [_][]const u8{top} });
        try tab.expect("top/a.txt,top/sub/b.txt", "[...input.files].map(f => f.webkitRelativePath).join()");
        try tab.expect("/top,/top/a.txt,/top/sub,/top/sub/b.txt", "tree(input.webkitEntries[0]).then(all => all.map(s => s.split(' ')[0]).join())");
    }
}

const cdp = @import("cdp_client.zig");
