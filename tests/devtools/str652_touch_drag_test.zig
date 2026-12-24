//! A client's touches and drags (GitHub #720): Input.dispatchTouchEvent,
//! Input.setInterceptDrags with Input.dragIntercepted, Input.dispatchDragEvent and
//! Input.cancelDragging. The events are Chrome 160's, asked with the same commands
//! (wpt-results/lanes/str652/720-evidence/chrome.txt), but where a test says that
//! they are not. client_calls_test.zig has the libraries' own calls beside Chrome's.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const cdp = @import("cdp_client.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{
    .{
        "/widgets",
        \\<!doctype html><title>widgets</title>
        \\<style>* { margin: 0 } #all > * { position: absolute; width: 100px; height: 40px; padding: 0; border: 0; box-sizing: border-box }</style>
        \\<div id=all>
        \\<div id=one style="left: 0; top: 0">one</div> <div id=two style="left: 200px; top: 0">two</div>
        \\<div id=source draggable=true style="left: 0; top: 100px">source</div> <div id=target style="left: 200px; top: 100px">target</div>
        \\<div id=other style="left: 400px; top: 100px">other</div> <input id=text style="left: 0; top: 200px">
        \\<input type=file id=file style="left: 200px; top: 200px"> <input type=file id=files multiple style="left: 400px; top: 200px">
        \\<input type=file id=off disabled style="left: 600px; top: 200px">
        \\</div>
        \\<script>
        \\said = [];
        \\const list = touches => [...touches].map(t => t.identifier + '@' + t.clientX + ',' + t.clientY + ' ' + t.target.id).join(' and ') || 'none';
        \\const say = e => {
        \\  let s = e.type + ' ' + (e.target.id || e.target.nodeName);
        \\  if (e.touches) s += ', changed ' + list(e.changedTouches) + ', down ' + list(e.touches) + ', on it ' + list(e.targetTouches);
        \\  else s += ' ' + e.clientX + ',' + e.clientY;
        \\  if (e.dataTransfer) s += ' [' + e.dataTransfer.types.join() + '] ' + e.dataTransfer.effectAllowed + '/' + e.dataTransfer.dropEffect;
        \\  if (!e.isTrusted) s += ' untrusted';
        \\  said.push(s);
        \\};
        \\hear = (...types) => { for (const type of types) addEventListener(type, say, { capture: true, passive: false }) };
        \\heard = () => said.splice(0).join('\n');
        \\source.addEventListener('dragstart', e => e.dataTransfer.setData('text/plain', 'dragged'));
        \\target.addEventListener('dragover', e => e.preventDefault());
        \\target.addEventListener('drop', e => { e.preventDefault(); said.push('dropped ' + JSON.stringify(e.dataTransfer.getData('text/plain'))) });
        \\</script>
        ,
        "",
    },
    .{ "/framed", "<!doctype html><title>framed</title><body style='margin: 0'><iframe src=/widgets style='position: absolute; left: 30px; top: 20px; width: 750px; height: 400px; border: 0'></iframe>", "" },
};

/// The widgets' page, whose recorder hears `types`, a list of quoted names.
fn open(f: *Fixture, comptime types: []const u8) !void {
    try f.start(.{}, &pages);
    errdefer f.stop();
    try f.enable();
    try f.navigate("/widgets");
    _ = try f.evaluate("hear(" ++ types ++ ")");
}

fn touch(f: *Fixture, comptime what: []const u8, comptime points: []const u8) !void {
    _ = try f.call("Input.dispatchTouchEvent", "{\"type\":\"" ++ what ++ "\",\"touchPoints\":[" ++ points ++ "]}");
}

fn mouse(f: *Fixture, comptime what: []const u8, comptime at: []const u8, comptime more: []const u8) !void {
    _ = try f.call("Input.dispatchMouseEvent", "{\"type\":\"" ++ what ++ "\"," ++ at ++ more ++ "}");
}

fn drag(f: *Fixture, comptime what: []const u8, comptime at: []const u8, data: []const u8) !void {
    _ = try f.call("Input.dispatchDragEvent", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"type\":\"" ++ what ++ "\"," ++ at ++ ",\"data\":{s}}}", .{data}));
}

/// Wait for the promise that `expression` makes.
fn finished(f: *Fixture, comptime expression: []const u8) !void {
    _ = try f.call("Runtime.evaluate", "{\"awaitPromise\":true,\"expression\":\"" ++ expression ++ "\"}");
}

/// The page heard these since it was asked last.
fn expectHeard(f: *Fixture, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, try f.evaluate("heard()"));
}

fn expectRefused(f: *Fixture, method: []const u8, params: []const u8, message: []const u8) !void {
    errdefer std.debug.print("{s} {s}\n", .{ method, params });
    const answer = f.rec.at(try f.rec.awaitResponse(try f.rec.send(method, params, f.session)));
    try testing.expectEqualStrings(message, cdp.stringAt(answer, "error.message") orelse "success");
}

const source = "\"x\":50,\"y\":120";
const target = "\"x\":250,\"y\":120";
const other = "\"x\":450,\"y\":120";
const pressed = ",\"button\":\"left\",\"buttons\":1,\"clickCount\":1";
const released = ",\"button\":\"left\",\"clickCount\":1";
const held = ",\"button\":\"left\",\"buttons\":1";

/// Press the mouse on the source and move it to the target, with the drag the
/// client's: the data that the client is told of.
fn takeDrag(f: *Fixture) ![]const u8 {
    try mouse(f, "mouseMoved", source, "");
    try mouse(f, "mousePressed", source, pressed);
    _ = try f.call("Input.setInterceptDrags", "{\"enabled\":true}");
    const before = f.rec.log.items.len;
    try mouse(f, "mouseMoved", target, held);
    _ = try f.call("Input.setInterceptDrags", "{\"enabled\":false}");
    for (f.rec.log.items[before..]) |message| {
        if (!std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse continue, "Input.dragIntercepted")) continue;
        return std.fmt.allocPrint(f.arena_state.allocator(), "{f}", .{std.json.fmt(cdp.at(message.value, "params.data").?, .{})});
    }
    return error.NothingIntercepted;
}

test "a finger comes down, moves and lifts: its pointer, its touch, and its tap's mouse" {
    var f: Fixture = .{};
    try open(&f, "'pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'touchstart', 'touchmove', 'touchend', 'touchcancel', 'mousedown', 'mouseup', 'click'");
    defer f.stop();
    try touch(&f, "touchStart", "{\"x\":50,\"y\":20}");
    try expectHeard(&f,
        \\pointerdown one 50,20
        \\touchstart one, changed 0@50,20 one, down 0@50,20 one, on it 0@50,20 one
    );
    // A touchMove that moves nothing is none, and of one that may be a tap still the touch
    // events say nothing (GitHub #1028).
    try touch(&f, "touchMove", "{\"x\":50,\"y\":20}");
    try touch(&f, "touchMove", "{\"x\":53,\"y\":22}");
    try expectHeard(&f, "pointermove one 53,22");
    try touch(&f, "touchEnd", "");
    try expectHeard(&f,
        \\pointerup one 53,22
        \\touchend one, changed 0@53,22 one, down none, on it none
        \\mousedown one 53,22
        \\mouseup one 53,22
        \\click one 53,22
    );
    // As Playwright sends a tap: the second command without the first's answer.
    const start = try f.rec.send("Input.dispatchTouchEvent", "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":250,\"y\":20}],\"modifiers\":1}", f.session);
    const end = try f.rec.send("Input.dispatchTouchEvent", "{\"type\":\"touchEnd\",\"touchPoints\":[],\"modifiers\":1}", f.session);
    _ = try f.rec.result(start);
    _ = try f.rec.result(end);
    try expectHeard(&f,
        \\pointerdown two 250,20
        \\touchstart two, changed 0@250,20 two, down 0@250,20 two, on it 0@250,20 two
        \\pointerup two 250,20
        \\touchend two, changed 0@250,20 two, down none, on it none
        \\mousedown two 250,20
        \\mouseup two 250,20
        \\click two 250,20
    );
}

test "a finger that goes far over an element does not click it" {
    var f: Fixture = .{};
    try open(&f, "'pointerup', 'touchend', 'mousedown', 'click'");
    defer f.stop();
    // The page keeps the finger's way for itself.
    _ = try f.evaluate("one.style.touchAction = 'none'");
    try touch(&f, "touchStart", "{\"x\":10,\"y\":20}");
    for ([_][]const u8{ "{\"x\":30,\"y\":20}", "{\"x\":60,\"y\":20}", "{\"x\":90,\"y\":20}" }) |point| {
        _ = try f.call("Input.dispatchTouchEvent", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"type\":\"touchMove\",\"touchPoints\":[{s}]}}", .{point}));
    }
    try touch(&f, "touchEnd", "");
    try expectHeard(&f,
        \\pointerup one 90,20
        \\touchend one, changed 0@90,20 one, down none, on it none
    );
}

test "two fingers, by the client's numbers: each comes down and lifts by itself, and they move together" {
    var f: Fixture = .{};
    try open(&f, "'pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'touchstart', 'touchmove', 'touchend', 'touchcancel', 'click'");
    defer f.stop();
    try touch(&f, "touchStart", "{\"x\":50,\"y\":20,\"id\":7},{\"x\":250,\"y\":20,\"id\":3}");
    try expectHeard(&f,
        \\pointerdown two 250,20
        \\touchstart two, changed 3@250,20 two, down 3@250,20 two, on it 3@250,20 two
        \\pointerdown one 50,20
        \\touchstart one, changed 7@50,20 one, down 3@250,20 two and 7@50,20 one, on it 7@50,20 one
    );
    // The event at each element names every finger that moved.
    try touch(&f, "touchMove", "{\"x\":70,\"y\":20,\"id\":7},{\"x\":270,\"y\":20,\"id\":3}");
    try expectHeard(&f,
        \\pointermove two 270,20
        \\pointermove one 70,20
        \\touchmove two, changed 3@270,20 two and 7@70,20 one, down 3@270,20 two and 7@70,20 one, on it 3@270,20 two
        \\touchmove one, changed 3@270,20 two and 7@70,20 one, down 3@270,20 two and 7@70,20 one, on it 7@70,20 one
    );
    // One of them alone, as Puppeteer's handles send them; the end names its finger
    // too.
    try touch(&f, "touchMove", "{\"x\":75,\"y\":20,\"id\":7}");
    try touch(&f, "touchEnd", "{\"x\":75,\"y\":20,\"id\":7}");
    try expectHeard(&f,
        \\pointermove one 75,20
        \\touchmove one, changed 7@75,20 one, down 3@270,20 two and 7@75,20 one, on it 7@75,20 one
        \\pointerup one 75,20
        \\touchend one, changed 7@75,20 one, down 3@270,20 two, on it none
    );
    // A new number is a new finger, in a touchMove too.
    try touch(&f, "touchMove", "{\"x\":50,\"y\":30,\"id\":1},{\"x\":271,\"y\":20,\"id\":3}");
    try expectHeard(&f,
        \\pointerdown one 50,30
        \\touchstart one, changed 1@50,30 one, down 1@50,30 one and 3@270,20 two, on it 1@50,30 one
        \\pointermove two 271,20
        \\touchmove two, changed 3@271,20 two, down 1@50,30 one and 3@271,20 two, on it 3@271,20 two
    );
    try touch(&f, "touchCancel", "");
    try expectHeard(&f,
        \\pointercancel one 50,30
        \\pointercancel two 271,20
        \\touchcancel one, changed 1@50,30 one and 3@271,20 two, down none, on it none
        \\touchcancel two, changed 1@50,30 one and 3@271,20 two, down none, on it none
    );
}

test "a finger has the size, the force and the angle that the client says" {
    var f: Fixture = .{};
    try open(&f, "'nothing'");
    defer f.stop();
    _ = try f.evaluate("for (const type of ['pointerdown', 'pointerup']) one.addEventListener(type, e => said.push(e.type + ' ' + [e.width, e.height, e.pressure, e.tiltX, e.twist, e.isPrimary].join()));" ++
        "for (const type of ['touchstart', 'touchend']) one.addEventListener(type, e => { const t = e.changedTouches[0]; said.push(e.type + ' ' + [t.radiusX, t.radiusY, t.force, t.rotationAngle].join()) }), ''");
    try touch(&f, "touchStart", "{\"x\":50,\"y\":20}");
    try touch(&f, "touchEnd", "");
    // The protocol's defaults; what has lifted presses no more.
    try expectHeard(&f,
        \\pointerdown 2,2,1,0,0,true
        \\touchstart 1,1,1,0
        \\pointerup 2,2,0,0,0,true
        \\touchend 1,1,1,0
    );
    try touch(&f, "touchStart", "{\"x\":50,\"y\":20,\"radiusX\":4,\"radiusY\":6,\"force\":0.25,\"rotationAngle\":30,\"tiltX\":10,\"twist\":5}");
    try touch(&f, "touchEnd", "");
    try expectHeard(&f,
        \\pointerdown 8,12,0.25,10,5,true
        \\touchstart 4,6,0.25,30
        \\pointerup 8,12,0,10,5,true
        \\touchend 4,6,0.25,30
    );
}

test "touches that Chrome refuses are refused in its words" {
    var f: Fixture = .{};
    try open(&f, "'touchstart', 'touchend'");
    defer f.stop();
    for ([_][2][]const u8{
        .{ "{\"type\":\"touchEnd\",\"touchPoints\":[]}", "Must send a TouchStart first to start a new touch." },
        .{ "{\"type\":\"touchMove\",\"touchPoints\":[{\"x\":1,\"y\":1}]}", "Must send a TouchStart first to start a new touch." },
        .{ "{\"type\":\"touchStart\",\"touchPoints\":[]}", "TouchStart and TouchMove must have at least one touch point." },
        .{ "{\"type\":\"touchCancel\",\"touchPoints\":[{\"x\":1,\"y\":1}]}", "TouchCancel must not have any touch points." },
        .{ "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":1,\"y\":1,\"id\":1},{\"x\":1,\"y\":1}]}", "All or none of the provided TouchPoints must supply ids." },
        .{ "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":1,\"y\":1,\"id\":32}]}", "TouchPoint id is out of valid range." },
        .{ "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":1e39,\"y\":1}]}", "Invalid coordinates" },
        .{ "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":1,\"y\":1,\"force\":2}]}", "'force' should be in the range of [0,1]" },
    }) |row| try expectRefused(&f, "Input.dispatchTouchEvent", row[0], row[1]);
    try expectHeard(&f, "");
    // Chrome says success, and the page hears nothing: the finger that is down stays.
    try touch(&f, "touchStart", "{\"x\":50,\"y\":20,\"id\":4}");
    try expectRefused(&f, "Input.dispatchTouchEvent", "{\"type\":\"touchEnd\",\"touchPoints\":[{\"x\":50,\"y\":20,\"id\":5}]}", "There is no touch with that id to end.");
    try touch(&f, "touchEnd", "");
    try expectHeard(&f,
        \\touchstart one, changed 4@50,20 one, down 4@50,20 one, on it 4@50,20 one
        \\touchend one, changed 4@50,20 one, down none, on it none
    );
}

const drags = "'pointercancel', 'mousemove', 'mouseup', 'click', 'dragstart', 'drag', 'dragenter', 'dragover', 'dragleave', 'drop', 'dragend'";

test "a drag that the client takes: it is told what is dragged, and the page hears the drag that it directs" {
    var f: Fixture = .{};
    try open(&f, drags);
    defer f.stop();
    const data = try takeDrag(&f);
    try testing.expectEqualStrings("{\"items\":[{\"mimeType\":\"text/plain\",\"data\":\"dragged\"}],\"dragOperationsMask\":-1}", data);
    // The mouse is the drag's until its end: the page hears no more of it.
    try mouse(&f, "mouseMoved", other, held);
    try expectHeard(&f,
        \\mousemove source 50,120
        \\mousemove target 250,120
        \\dragstart source 50,120 [] uninitialized/none
        \\pointercancel target 250,120
    );
    // The first command at a new target is its dragenter alone.
    try drag(&f, "dragEnter", target, data);
    try expectHeard(&f,
        \\drag source 250,120 [text/plain] uninitialized/none
        \\dragenter target 250,120 [text/plain] uninitialized/copy
    );
    try drag(&f, "dragOver", target, data);
    try expectHeard(&f, "dragover target 250,120 [text/plain] uninitialized/copy");
    try drag(&f, "dragOver", target, data);
    try expectHeard(&f,
        \\drag source 250,120 [text/plain] uninitialized/none
        \\dragover target 250,120 [text/plain] uninitialized/copy
    );
    try drag(&f, "dragOver", other, data);
    try drag(&f, "dragOver", target, data);
    try expectHeard(&f,
        \\drag source 450,120 [text/plain] uninitialized/none
        \\dragenter other 450,120 [text/plain] uninitialized/copy
        \\dragleave target 450,120 [text/plain] uninitialized/none
        \\drag source 250,120 [text/plain] uninitialized/none
        \\dragenter target 250,120 [text/plain] uninitialized/copy
        \\dragleave other 250,120 [text/plain] uninitialized/none
    );
    // The button is not released besides (Playwright does not), and the next press is
    // one all the same.
    try drag(&f, "drop", target, data);
    try expectHeard(&f,
        \\dragover target 250,120 [text/plain] uninitialized/copy
        \\drop target 250,120 [text/plain] uninitialized/copy
        \\dropped "dragged"
        \\dragend source 250,120 [text/plain] uninitialized/copy
    );
    try mouse(&f, "mousePressed", other, pressed);
    try mouse(&f, "mouseReleased", other, released);
    try expectHeard(&f,
        \\mouseup other 450,120
        \\click other 450,120
    );
    // Released, as Puppeteer does, it is heard, and is no click.
    const again = try takeDrag(&f);
    try drag(&f, "dragEnter", target, again);
    try drag(&f, "drop", target, again);
    _ = try f.evaluate("heard()");
    try mouse(&f, "mouseReleased", target, released);
    try expectHeard(&f, "mouseup target 250,120");
    // A move that says that no button is down ends the press too.
    try mouse(&f, "mousePressed", source, pressed);
    try mouse(&f, "mouseMoved", other, ",\"buttons\":0");
    try mouse(&f, "mousePressed", other, pressed);
    try mouse(&f, "mouseReleased", other, released);
    try expectHeard(&f,
        \\mousemove other 450,120
        \\mouseup other 450,120
        \\click other 450,120
    );
}

test "a drag that is over tells its source what became of it, whether the page cancels the drop or not" {
    var f: Fixture = .{};
    try open(&f, "'dragenter', 'drop', 'dragend'");
    defer f.stop();
    _ = try f.evaluate("source.addEventListener('dragstart', e => { e.dataTransfer.effectAllowed = allowed }), other.addEventListener('dragover', e => e.preventDefault()), ''");
    for ([_][3][]const u8{
        .{ "uninitialized", "uninitialized/copy", "copy" },
        .{ "copy", "copy/copy", "copy" },
        .{ "link", "link/link", "link" },
        .{ "move", "move/move", "move" },
        .{ "copyLink", "copyLink/copy", "copy" },
        // A drag with no key held moves, where the source allows it.
        .{ "copyMove", "copyMove/move", "move" },
        .{ "linkMove", "linkMove/move", "move" },
        .{ "all", "all/copy", "copy" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const arena = f.arena_state.allocator();
        _ = try f.evaluate(try std.fmt.allocPrint(arena, "allowed = '{s}', said.length = 0, ''", .{row[0]}));
        try mouse(&f, "mouseMoved", source, "");
        try mouse(&f, "mousePressed", source, pressed);
        try mouse(&f, "mouseMoved", other, held);
        try mouse(&f, "mouseReleased", other, released);
        // Nothing cancels the drop there.
        try expectHeard(&f, try std.fmt.allocPrint(arena,
            \\dragenter other 450,120 [text/plain] {s}
            \\drop other 450,120 [text/plain] {s}
            \\dragend source 450,120 [text/plain] {s}/{s}
        , .{ row[1], row[1], row[0], row[2] }));
    }
}

test "a drag that the client takes in a frame says where it is there" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/framed");
    _ = try f.evaluate("frames[0].hear(" ++ drags ++ ")");
    const at_source = "\"x\":80,\"y\":140";
    const at_target = "\"x\":280,\"y\":140";
    try mouse(&f, "mouseMoved", at_source, "");
    try mouse(&f, "mousePressed", at_source, pressed);
    _ = try f.call("Input.setInterceptDrags", "{\"enabled\":true}");
    try mouse(&f, "mouseMoved", at_target, held);
    const data = "{\"items\":[{\"mimeType\":\"text/plain\",\"data\":\"dragged\"}],\"dragOperationsMask\":-1}";
    try drag(&f, "dragEnter", at_target, data);
    try drag(&f, "drop", at_target, data);
    try testing.expectEqualStrings(
        \\mousemove source 50,120
        \\mousemove target 250,120
        \\dragstart source 50,120 [] uninitialized/none
        \\pointercancel target 250,120
        \\drag source 250,120 [text/plain] uninitialized/none
        \\dragenter target 250,120 [text/plain] uninitialized/copy
        \\dragover target 250,120 [text/plain] uninitialized/copy
        \\drop target 250,120 [text/plain] uninitialized/copy
        \\dropped "dragged"
        \\dragend source 250,120 [text/plain] uninitialized/copy
    , try f.evaluate("frames[0].heard()"));
}

test "a drag that the client takes and gives up: the page hears its end, and the button's release, which is no click" {
    var f: Fixture = .{};
    try open(&f, drags);
    defer f.stop();
    const data = try takeDrag(&f);
    try drag(&f, "dragEnter", target, data);
    _ = try f.evaluate("heard()");
    // As Playwright does for the Escape key: with no data.
    try drag(&f, "dragCancel", target, "{\"items\":[],\"dragOperationsMask\":65535}");
    try expectHeard(&f, "dragend source 250,120 [text/plain] uninitialized/none");
    try mouse(&f, "mouseReleased", target, released);
    try expectHeard(&f, "mouseup target 250,120");
    // Dropped where nothing takes it, it fails.
    const again = try takeDrag(&f);
    try drag(&f, "dragEnter", other, again);
    _ = try f.evaluate("heard()");
    try drag(&f, "drop", other, again);
    try expectHeard(&f,
        \\dragover other 450,120 [text/plain] uninitialized/copy
        \\dragleave other 450,120 [text/plain] uninitialized/none
        \\dragend source 450,120 [text/plain] uninitialized/none
    );
    // Taken, and nothing more said of it: the next press gives it up. In Chrome the
    // page would hear no mouse any more.
    _ = try takeDrag(&f);
    try mouse(&f, "mouseReleased", target, released);
    _ = try f.evaluate("heard()");
    try mouse(&f, "mousePressed", other, pressed);
    try mouse(&f, "mouseReleased", other, released);
    try expectHeard(&f,
        \\dragend source 250,120 [text/plain] uninitialized/none
        \\mouseup other 450,120
        \\click other 450,120
    );
}

test "the client says what is dropped, and what the source allows" {
    var f: Fixture = .{};
    try open(&f, "'drop'");
    defer f.stop();
    _ = try f.evaluate("source.addEventListener('dragstart', e => { const d = e.dataTransfer; d.effectAllowed = 'move'; d.setData('text/html', '<b>x</b>'); d.setData('application/x-mine', 'mine');" ++
        "d.items.add(new File(['made'], 'made.txt', { type: 'text/plain' })) });" ++
        "target.addEventListener('dragover', e => { if (e.dataTransfer.effectAllowed !== 'uninitialized') e.dataTransfer.dropEffect = 'move' });" ++
        "target.addEventListener('drop', e => said.push([...e.dataTransfer.files].map(file => file.name).join() || 'no file')), ''");
    const data = try takeDrag(&f);
    try testing.expectEqualStrings("{\"items\":[{\"mimeType\":\"text/plain\",\"data\":\"dragged\"},{\"mimeType\":\"text/html\",\"data\":\"<b>x</b>\"}," ++
        "{\"mimeType\":\"application/x-mine\",\"data\":\"mine\"}],\"dragOperationsMask\":16}", data);
    // Given back as it was told, it is the page's own, a File of the page's among it,
    // which the client is not told of (Chrome's page gets none).
    try drag(&f, "dragEnter", target, data);
    try drag(&f, "drop", target, data);
    try expectHeard(&f,
        \\drop target 250,120 [text/plain,text/html,application/x-mine,Files] move/move
        \\dropped "dragged"
        \\made.txt
    );
    // Other data is the client's.
    _ = try takeDrag(&f);
    const own = "{\"items\":[{\"mimeType\":\"text/plain\",\"data\":\"another\"}],\"dragOperationsMask\":16}";
    try drag(&f, "dragEnter", target, own);
    try drag(&f, "drop", target, own);
    try expectHeard(&f,
        \\drop target 250,120 [text/plain] move/move
        \\dropped "another"
        \\no file
    );
}

test "a drag that comes from outside the page has no source, and its own data" {
    var f: Fixture = .{};
    try open(&f, drags);
    defer f.stop();
    const data = "{\"items\":[{\"mimeType\":\"text/plain\",\"data\":\"given\"},{\"mimeType\":\"text/uri-list\",\"data\":\"http://a.test/\",\"title\":\"a\"}],\"dragOperationsMask\":1}";
    try drag(&f, "dragEnter", target, data);
    try drag(&f, "dragOver", target, data);
    try expectHeard(&f,
        \\dragenter target 250,120 [text/plain,text/uri-list] copy/copy
        \\dragover target 250,120 [text/plain,text/uri-list] copy/copy
    );
    // The mouse is another device.
    try mouse(&f, "mousePressed", other, pressed);
    try mouse(&f, "mouseReleased", other, released);
    try drag(&f, "drop", target, data);
    try expectHeard(&f,
        \\mouseup other 450,120
        \\click other 450,120
        \\dragover target 250,120 [text/plain,text/uri-list] copy/copy
        \\drop target 250,120 [text/plain,text/uri-list] copy/copy
        \\dropped "given"
    );
    // A field takes the text by itself.
    try drag(&f, "dragEnter", "\"x\":50,\"y\":220", data);
    try drag(&f, "drop", "\"x\":50,\"y\":220", data);
    try testing.expectEqualStrings("given", try f.evaluate("heard(), text.value"));
    // A drop with nothing before it, which Chrome answers with success and does not
    // do, and a drag that is given up, which its target hears of.
    try drag(&f, "drop", target, data);
    try expectHeard(&f,
        \\dragenter target 250,120 [text/plain,text/uri-list] copy/copy
        \\dragover target 250,120 [text/plain,text/uri-list] copy/copy
        \\drop target 250,120 [text/plain,text/uri-list] copy/copy
        \\dropped "given"
    );
    try drag(&f, "dragOver", target, data);
    try drag(&f, "dragCancel", target, data);
    try expectHeard(&f,
        \\dragenter target 250,120 [text/plain,text/uri-list] copy/copy
        \\dragleave target 250,120 [text/plain,text/uri-list] copy/none
    );
}

test "the client drops files: the page has their names and what is in them, and nothing of where they are" {
    var f: Fixture = .{};
    try open(&f, "'input', 'change'");
    defer f.stop();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "one.txt", .data = "first" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "two.png", .data = "second" });
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const root = buffer[0..try tmp.dir.realPathFile(testing.io, ".", &buffer)];
    const arena = f.arena_state.allocator();
    const Data = struct { items: []const u32 = &.{}, files: []const []const u8, dragOperationsMask: u32 = 1 };
    const one = try std.fs.path.join(arena, &.{ root, "one.txt" });
    const two = try std.fs.path.join(arena, &.{ root, "two.png" });
    const single = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(Data{ .files = &.{one} }, .{})});
    const both = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(Data{ .files = &.{ one, two } }, .{})});
    _ = try f.evaluate("for (const type of ['dragenter', 'dragover', 'drop']) target.addEventListener(type, e => { const d = e.dataTransfer;" ++
        "said.push([type, d.types, d.files.length, ...[...d.items].map(item => item.kind + ' ' + item.type)].join(' ')); if (type === 'drop') dropped = [...d.files] }), ''");
    try drag(&f, "dragEnter", target, both);
    try drag(&f, "drop", target, both);
    try expectHeard(&f,
        \\dragenter Files 0 file text/plain file image/png
        \\dragover Files 0 file text/plain file image/png
        \\dropped ""
        \\drop Files 2 file text/plain file image/png
    );
    try testing.expectEqualStrings("one.txt text/plain 5 |two.png image/png 6 ", try f.evaluate("dropped.map(file => [file.name, file.type, file.size, file.webkitRelativePath].join(' ')).join('|')"));
    // What the page can read of a file says nothing of the directory.
    const told = try f.evaluate("dropped.map(file => { let all = String(file); for (const key in file) all += ' ' + file[key]; return all }).join()");
    try testing.expect(std.mem.indexOf(u8, told, std.fs.path.basename(root)) == null);
    try finished(&f, "Promise.all(dropped.map(file => file.text())).then(texts => said.push(texts.join()))");
    try expectHeard(&f, "first,second");
    // A path that names nothing is a file that cannot be read, as for
    // DOM.setFileInputFiles.
    const missing = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(Data{ .files = &.{try std.fs.path.join(arena, &.{ root, "gone.txt" })} }, .{})});
    try drag(&f, "drop", target, missing);
    try finished(&f, "heard(), dropped[0].text().catch(e => said.push(dropped[0].name + ' ' + dropped[0].size + ' ' + e.name))");
    try expectHeard(&f, "gone.txt 0 NotFoundError");
    // A file input takes as many as it can have, unless it is disabled.
    const file_at = "\"x\":250,\"y\":220";
    const files_at = "\"x\":450,\"y\":220";
    try drag(&f, "drop", file_at, both);
    try drag(&f, "drop", "\"x\":650,\"y\":220", single);
    try expectHeard(&f, "");
    try drag(&f, "drop", file_at, single);
    try drag(&f, "drop", files_at, both);
    try expectHeard(&f,
        \\input file undefined,undefined
        \\change file undefined,undefined
        \\input files undefined,undefined
        \\change files undefined,undefined
    );
    try testing.expectEqualStrings("one.txt|one.txt,two.png|", try f.evaluate("[file, files, off].map(input => [...input.files].map(file => file.name).join()).join('|')"));
}

test "Input.cancelDragging ends the drag that the mouse has begun" {
    var f: Fixture = .{};
    try open(&f, "'dragstart', 'dragleave', 'dragend', 'mouseup', 'click'");
    defer f.stop();
    _ = try f.call("Input.cancelDragging", "{}");
    try mouse(&f, "mouseMoved", source, "");
    try mouse(&f, "mousePressed", source, pressed);
    try mouse(&f, "mouseMoved", target, held);
    _ = try f.call("Input.cancelDragging", "{}");
    try mouse(&f, "mouseReleased", target, released);
    try expectHeard(&f,
        \\dragstart source 50,120 [] uninitialized/none
        \\dragleave target 250,120 [text/plain] uninitialized/none
        \\dragend source 250,120 [text/plain] uninitialized/none
        \\mouseup target 250,120
    );
}
