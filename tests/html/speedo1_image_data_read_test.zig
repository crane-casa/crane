//! `imageData.data` in a loop over pixels is read by the engine itself, from the object: no call out of JavaScript for each read (GitHub #2015; engines/v8
//! kept_answers.zig). MotionMark's Images reads it nine times for each pixel. The accessor stays what WebIDL 3.7.6 makes it: on the prototype, with a getter
//! that is a built-in function and throws for another object.
//!
//! Debug builds count the calls that do leave; a release reads 0.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

fn leaves(page: helpers.Page) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, "kept_answer_getter_calls")) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.browser.traversableRealm(page.browser.hostTraversableId().?).?, Read.steps, &read);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

fn answers(page: helpers.Page, comptime want: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn readInALoop() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const context = document.createElement('canvas').getContext('2d'); context.fillRect(0, 0, 10, 10);
        \\globalThis.kinds = { made: () => new ImageData(10, 10), given: () => new ImageData(new Uint8ClampedArray(400), 10), read: () => context.getImageData(0, 0, 10, 10),
        \\  blank: () => context.createImageData(10, 10), floats: () => new ImageData(10, 10, { pixelFormat: 'rgba-float16' }), copied: () => structuredClone(context.getImageData(0, 0, 10, 10)) };
        \\globalThis.sum = d => { let s = 0; for (let j = 0; j < 400; j++) s += d.data[j]; return s; };
    );
    inline for (.{ .{ "made", "0" }, .{ "given", "0" }, .{ "read", "25500" }, .{ "blank", "0" }, .{ "floats", "0" }, .{ "copied", "25500" } }) |kind| {
        try page.run("globalThis.image = kinds." ++ kind[0] ++ "();");
        const before = try leaves(page);
        try answers(page, kind[1], "String(sum(image))");
        try testing.expectEqual(before, try leaves(page));
    }
    // One and the same array each time, and the one that was given.
    try answers(page, "true true", "const array = new Uint8ClampedArray(4), of = new ImageData(array, 1); (of.data === array) + ' ' + (image.data === image.data)");
    // The array lives as long as the object, and what is written into it is what the canvas gets.
    try page.run("collectNow(); image.data[0] = 7;");
    try answers(page, "7 400", "image.data[0] + ' ' + image.data.length");
}

test "a loop over an ImageData's pixels never leaves JavaScript for its data" {
    try helpers.onFreshThread(readInALoop);
}

fn clonedFirst() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The realm's first ImageData comes out of a message, and nothing has asked for the interface there.
    try page.run(
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow; globalThis.heard = null;
        \\frame.onmessage = event => { heard = event.data; };
        \\const image = new ImageData(10, 10); image.data.fill(3); frame.postMessage({ of: [image] }, '*');
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the message")) {
        const come = try page.evaluate("String(heard !== null)");
        defer testing.allocator.free(come);
        if (std.mem.eql(u8, come, "true")) break;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run("globalThis.sum = d => { let s = 0; for (let j = 0; j < 400; j++) s += d.data[j]; return s; };");
    const before = try leaves(page);
    try answers(page, "1200 true", "sum(heard.of[0]) + ' ' + (heard.of[0] instanceof frame.ImageData)");
    try testing.expectEqual(before, try leaves(page));
}

test "nor for one that a message brought to a window that had none" {
    try helpers.onFreshThread(clonedFirst);
}

fn accessor() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.image = new ImageData(1, 1);
        \\globalThis.given = Object.getOwnPropertyDescriptor(ImageData.prototype, 'data'), globalThis.other = Object.getOwnPropertyDescriptor(ImageData.prototype, 'width');
        \\globalThis.said = f => { try { return String(f()); } catch (e) { return (e instanceof TypeError) + ' ' + e.name + ': ' + e.message; } };
    );
    // WebIDL 3.7.6: an accessor of the prototype, enumerable and configurable, and none of the object.
    try answers(page, "true true undefined false data", "[given.enumerable, given.configurable, String(given.set), image.hasOwnProperty('data'), Object.keys(ImageData.prototype).filter(k => k == 'data')].join(' ')");
    // Its getter is a built-in function, as any other's.
    try answers(page, "function get data() { [native code] }|get data|0|length,name|true|false", "[given.get, given.get.name, given.get.length, Object.getOwnPropertyNames(given.get), Object.getPrototypeOf(given.get) === Function.prototype, 'prototype' in given.get].join('|')");
    try answers(page, "true", "String(Object.getOwnPropertyNames(given.get).join() == Object.getOwnPropertyNames(other.get).join())");
    // On anything else it throws what the getter of `width` throws there.
    try answers(page, "", "[{}, null, undefined, 5, 'text', () => {}, ImageData.prototype, Object.create(image), new Proxy(image, {}), document].filter(x => said(() => given.get.call(x)) != said(() => other.get.call(x)) || !said(() => given.get.call(x)).startsWith('true TypeError')).length || ''");
    try answers(page, "true", "String(said(() => new given.get).startsWith('true TypeError'))");
    // Its error has no line of ours: the first is of the page's function that called it, as that of `width`'s getter is.
    try page.run("globalThis.first = (get) => { try { get.call({}); } catch (e) { return e.stack.split('\\n')[1]; } };");
    try answers(page, "true true", "const at = first(given.get); (at == first(other.get)) + ' ' + at.includes('at globalThis.first')");
    // Script that has replaced it is not overruled, and the names it put in the way of ours are not asked.
    try answers(page, "mine", "Object.defineProperty(ImageData.prototype, 'data', { get() { return 'mine'; }, configurable: true }); new ImageData(1, 1).data");
}

test "ImageData's data stays an accessor of the prototype whose getter is a built-in function" {
    try helpers.onFreshThread(accessor);
}

fn otherRealms() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow;");
    // The getter of one window's on an object of another's, both ways, and an object that was made while the page had changed what the languages's own are.
    try answers(page, "4 4 4", "const g = w => Object.getOwnPropertyDescriptor(w.ImageData.prototype, 'data').get; [g(window).call(new frame.ImageData(1, 1)).length, g(frame).call(new ImageData(1, 1)).length, new frame.ImageData(1, 1).data.length].join(' ')");
    try answers(page, "8", "Object.defineProperty(Object.prototype, 'get', { value: 1, configurable: true, writable: true }); Function.prototype.call = Reflect.apply = Object.getOwnPropertyDescriptor = Object.defineProperty = () => { throw 'asked'; }; document.body.appendChild(document.createElement('iframe')).contentWindow.eval('new ImageData(2, 1).data.length') + ''");
    // A subclass's object is one too.
    try answers(page, "true 4", "class Mine extends ImageData { constructor() { super(1, 1); this.kept = this.data; } } const mine = new Mine; (mine.kept === mine.data) + ' ' + mine.data.length");
}

test "it answers for an ImageData of another window, and of a page that changed the language's functions" {
    try helpers.onFreshThread(otherRealms);
}
