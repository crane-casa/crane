//! The Gamepad API with simulated gamepads (GitHub #276, specs/w3c/gamepad.md): the test is the embedder that supplies them
//! (Browser.setGamepads), and hears what a page wants of their motors (host_events `gamepad_effect`).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Pad = platform.GamepadState;

/// Four axes and seventeen buttons, as the Standard Gamepad; `pressed` of them is.
fn standard(device: u64, pressed: ?usize) Pad {
    var pad: Pad = .{ .device = device, .mapping = .standard, .axis_count = 4, .button_count = 17, .effects = .{ .dual_rumble = true } };
    const id = "Simulated pad \u{2116} 1 (Vendor: 0001 Product: 0002)";
    @memcpy(pad.id[0..id.len], id);
    pad.id_length = id.len;
    if (pressed) |button| pad.buttons[button] = .{ .value = 1, .pressed = true, .touched = true };
    return pad;
}

const Table = struct {
    page: helpers.Page,
    heard: std.ArrayList(u8) = .empty,

    fn open() !Table {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(
            \\globalThis.heard = [];
            \\for (const type of ['gamepadconnected', 'gamepaddisconnected'])
            \\  addEventListener(type, e => heard.push(`${type.slice(7)} ${e.gamepad.index} ${e.gamepad.connected} ${e.isTrusted} ${e instanceof GamepadEvent}`));
            \\globalThis.take = () => heard.splice(0).join(', ');
            \\globalThis.list = () => navigator.getGamepads().map(pad => pad && `${pad.index}:${pad.buttons.findIndex(b => b.pressed)}`).join(' ');
        );
        return .{ .page = page };
    }

    fn close(self: *Table) void {
        self.heard.deinit(testing.allocator);
        self.page.close();
    }

    fn set(self: *const Table, pads: []const Pad) !void {
        try self.page.browser.setGamepads(pads);
        try self.page.settle();
    }

    fn expect(self: *const Table, expected: []const u8, source: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    /// The embedder's motors: what they are told, a word each.
    fn listen(self: *Table) !void {
        try self.page.browser.addListener(.{ .context = self, .on_event = hear });
    }

    fn hear(context: *anyopaque, event: *const browser_mod.host_events.Event) void {
        const self: *Table = @ptrCast(@alignCast(context));
        const played = if (event.* == .gamepad_effect) event.gamepad_effect else return;
        const effect = played.effect orelse return self.heard.print(testing.allocator, "{d} still;", .{played.device}) catch {};
        self.heard.print(testing.allocator, "{d} {s} {d}+{d} {d} {d} {d} {d};", .{
            played.device,         @tagName(effect.kind), effect.start_delay,   effect.duration, effect.strong_magnitude,
            effect.weak_magnitude, effect.left_trigger,   effect.right_trigger,
        }) catch {};
    }

    fn expectHeard(self: *Table, expected: []const u8) !void {
        defer self.heard.clearRetainingCapacity();
        try testing.expectEqualStrings(expected, self.heard.items);
    }
};

fn firstPress() !void {
    var table = try Table.open();
    defer table.close();
    // It is there, and the page does not know.
    try table.set(&.{standard(7, null)});
    try table.expect("", "take()");
    try table.expect("0", "navigator.getGamepads().length");
    // The first press.
    try table.set(&.{standard(7, 3)});
    try table.expect("connected 0 true true true", "take()");
    try table.expect("0:3", "list()");
    try table.expect("true", "globalThis.pad = navigator.getGamepads()[0]; pad instanceof Gamepad && pad.connected && pad.timestamp > 0");
    try table.expect("Simulated pad \u{2116} 1 (Vendor: 0001 Product: 0002)|standard|4|17|0", "[pad.id, pad.mapping, pad.axes.length, pad.buttons.length, pad.index].join('|')");
    try table.expect("true true 1 false false 0", "[3, 4].map(i => `${pad.buttons[i].pressed} ${pad.buttons[i].touched} ${pad.buttons[i].value}`).join(' ')");
    try table.expect("true", "Object.isFrozen(pad.axes) && Object.isFrozen(pad.buttons) && pad.axes === pad.axes && pad.buttons === pad.buttons && pad.buttons[0] instanceof GamepadButton");
    // New values: the same Gamepad and GamepadButtons, and an array of axes that changes with them.
    try table.page.run("globalThis.before = { axes: pad.axes, buttons: pad.buttons, time: pad.timestamp }; pad.mine = 'kept'");
    var moved = standard(7, null);
    moved.axes[1] = -0.25;
    moved.buttons[6] = .{ .value = 0.125, .pressed = false, .touched = true };
    try table.set(&.{moved});
    try table.expect("true", "navigator.getGamepads()[0] === pad && pad.axes !== before.axes && pad.buttons === before.buttons && pad.timestamp >= before.time");
    try table.expect("0,-0.25,0,0 0,0,0,0 false 0.125 true", "[pad.axes, before.axes, pad.buttons[3].pressed, pad.buttons[6].value, pad.buttons[6].touched].join(' ')");
    // The same again is no news.
    try table.page.run("before.time = pad.timestamp; before.axes = pad.axes");
    try table.set(&.{moved});
    try table.expect("true", "before.time === pad.timestamp && before.axes === pad.axes");
    // The list is the page's own each time, and no collection takes what is in it.
    try table.expect("false", "navigator.getGamepads() === navigator.getGamepads()");
    try table.page.run("pad = before = null");
    try table.page.turn();
    try table.page.run("collectNow()");
    try table.expect("kept", "navigator.getGamepads()[0].mine");
    try table.expect("", "take()");
}

test "a page learns of a gamepad at the first press, and reads how it stands" {
    try helpers.onFreshThread(firstPress);
}

fn comeAndGo() !void {
    var table = try Table.open();
    defer table.close();
    try table.set(&.{ standard(7, null), standard(8, null) });
    // A press on one shows both.
    try table.set(&.{ standard(7, null), standard(8, 0) });
    try table.expect("connected 0 true true true, connected 1 true true true", "take()");
    // The first goes: its index is free, and what the page holds of it says so.
    try table.page.run("globalThis.first = navigator.getGamepads()[0]");
    try table.set(&.{standard(8, 0)});
    try table.expect("disconnected 0 false true true", "take()");
    try table.expect("null 1:0 false", "`${navigator.getGamepads()[0]} ${list().trim()} ${first.connected}`");
    // Another one takes it.
    try table.set(&.{ standard(8, 0), standard(9, null) });
    try table.expect("connected 0 true true true", "take()");
    try table.expect("0:-1 1:0 false", "`${list()} ${navigator.getGamepads()[0] === first}`");
    // The last one goes, and then none is left.
    try table.set(&.{standard(9, null)});
    try table.expect("1", "navigator.getGamepads().length");
    try table.set(&.{});
    try table.expect("0", "navigator.getGamepads().length");
    try table.expect("disconnected 1 false true true, disconnected 0 false true true", "take()");
}

test "gamepads come and go: the lowest free index, and an event for each" {
    try helpers.onFreshThread(comeAndGo);
}

fn nobodysHand() !void {
    var table = try Table.open();
    defer table.close();
    // A switch that is on, and a stick that lies where it was left, from the start: nobody has touched them.
    var resting = standard(7, 5);
    resting.axes[0] = 1;
    try table.set(&.{resting});
    resting.axes[1] = 0.25;
    try table.set(&.{resting});
    try table.expect("0", "navigator.getGamepads().length");
    // The stick comes near its rest, and is moved.
    resting.axes[0] = 0;
    try table.set(&.{resting});
    try table.expect("0", "navigator.getGamepads().length");
    resting.axes[0] = -0.75;
    try table.set(&.{resting});
    try table.expect("1", "navigator.getGamepads().length");
}

test "a button that is down from the start is nobody's press, and a stick that moves is" {
    try helpers.onFreshThread(nobodysHand);
}

fn frames() !void {
    var table = try Table.open();
    defer table.close();
    try table.page.run(
        \\globalThis.frame = allow => { const f = document.createElement('iframe'); f.allow = allow; document.body.append(f);
        \\  f.contentWindow.heard = []; for (const type of ['gamepadconnected', 'gamepaddisconnected']) f.contentWindow.addEventListener(type, e => f.contentWindow.heard.push(`${type.slice(7)} ${e.gamepad instanceof f.contentWindow.Gamepad}`)); return f; };
        \\globalThis.shut = frame("gamepad 'none'"); globalThis.free = frame('');
    );
    try table.set(&.{standard(7, null)});
    try table.set(&.{standard(7, 1)});
    try table.expect("SecurityError 0", "try { shut.contentWindow.navigator.getGamepads(); 'nothing' } catch (e) { `${e.name} ${shut.contentWindow.heard.length}` }");
    // Each Navigator has Gamepads of its own.
    try table.expect("connected true 1 false", "`${free.contentWindow.heard} ${free.contentWindow.navigator.getGamepads().length} ${free.contentWindow.navigator.getGamepads()[0] === navigator.getGamepads()[0]}`");
    // A frame that leaves in the middle of it, and its navigator asked behind it.
    try table.page.run("globalThis.gone = free.contentWindow.navigator; addEventListener('gamepaddisconnected', () => { shut.remove(); free.remove(); })");
    try table.set(&.{});
    try table.expect("disconnected 0 false true true", "take().replace('connected 0 true true true, ', '')");
    try table.expect("0", "gone.getGamepads().length");
    try table.page.run("collectNow()");
    // A page that came after the press knows nothing, until the next one.
    try table.set(&.{standard(7, null)});
    try table.page.run("globalThis.late = frame('')");
    try table.expect("0", "late.contentWindow.navigator.getGamepads().length");
    try table.set(&.{standard(7, 2)});
    try table.expect("connected true", "late.contentWindow.heard.join()");
}

test "each frame has its own, and one without the policy none" {
    try helpers.onFreshThread(frames);
}

fn vibrations() !void {
    var table = try Table.open();
    defer table.close();
    try table.listen();
    try table.set(&.{standard(7, null)});
    try table.set(&.{standard(7, 1)});
    try table.page.run(
        \\globalThis.motor = navigator.getGamepads()[0].vibrationActuator;
        \\globalThis.out = [];
        \\globalThis.play = (name, type, params) => motor.playEffect(type, params).then(r => out.push(`${name} ${r}`), e => out.push(`${name} ${e.name}`));
        \\globalThis.told = () => out.splice(0).join(', ');
    );
    try table.expect("true dual-rumble true", "`${motor === navigator.getGamepads()[0].vibrationActuator} ${motor.effects} ${motor.effects === motor.effects && Object.isFrozen(motor.effects)}`");
    // One that comes to its end.
    try table.page.run("play('a', 'dual-rumble', { duration: 2, startDelay: 1, strongMagnitude: 1, weakMagnitude: 0.5, leftTrigger: 1 })");
    try table.page.settle();
    try table.expectHeard("7 dual_rumble 1+2 1 0.5 0 0;");
    try table.expect("a complete", "told()");
    // One that another replaces, and that one stopped.
    try table.page.run("play('a', 'dual-rumble', { duration: 5000 }); play('b', 'dual-rumble', { duration: 4000 }); motor.reset().then(r => out.push(`reset ${r}`))");
    try table.page.settle();
    try table.expectHeard("7 dual_rumble 0+5000 0 0 0 0;7 dual_rumble 0+4000 0 0 0 0;7 still;");
    try table.expect("reset complete, a preempted, b preempted", "told()");
    // One that plays as the page is hidden, and one that a hidden page asks for.
    try table.page.run("play('a', 'dual-rumble', { duration: 5000 })");
    const own = @import("html").platform_state.in(table.page.browser.scope) orelse return error.NoPlatform;
    platform.adapter.postEvent(own, &.{ .kind = .visibility_changed, .visibility = .hidden });
    try table.page.settle();
    try table.expectHeard("7 dual_rumble 0+5000 0 0 0 0;7 still;");
    try table.expect("a preempted", "told()");
    try table.page.run("play('hidden', 'dual-rumble', {}); motor.reset().catch(e => out.push(`reset ${e.name}`))");
    try table.page.settle();
    try table.expect("hidden InvalidStateError, reset InvalidStateError", "told()");
    platform.adapter.postEvent(own, &.{ .kind = .visibility_changed, .visibility = .visible });
    try table.page.settle();
    // What is none.
    try table.page.run(
        \\play('long', 'dual-rumble', { duration: 4999, startDelay: 2 }); play('strong', 'dual-rumble', { strongMagnitude: 1.5 });
        \\play('trigger', 'trigger-rumble', { leftTrigger: -1 }); play('other', 'trigger-rumble', {}); play('word', 'rumble', {});
    );
    try table.page.settle();
    try table.expectHeard("");
    try table.expect("long TypeError, strong TypeError, trigger TypeError, other NotSupportedError, word TypeError", "told()");
    // A pad that is gone plays nothing.
    try table.page.run("globalThis.kept = navigator.getGamepads()[0]");
    try table.set(&.{});
    try table.page.run("play('gone', 'dual-rumble', { duration: 1 })");
    try table.page.settle();
    try table.expectHeard("");
    try table.expect("gone NotSupportedError", "told()");
    // A page that leaves while one plays.
    try table.set(&.{standard(7, 1)});
    try table.page.run(
        \\const f = document.createElement('iframe'); document.body.append(f); globalThis.f = f;
    );
    try table.set(&.{standard(7, null)});
    try table.set(&.{standard(7, 1)});
    try table.page.run("f.contentWindow.navigator.getGamepads()[0].vibrationActuator.playEffect('dual-rumble', { duration: 5000 }); f.remove()");
    try table.expectHeard("7 dual_rumble 0+5000 0 0 0 0;7 still;");
}

test "a vibration ends, is replaced, is stopped and is refused" {
    try helpers.onFreshThread(vibrations);
}

fn noGamepad() !void {
    var table = try Table.open();
    defer table.close();
    var wrong: [2]Pad = @splat(standard(7, null));
    try testing.expectError(error.InvalidArgument, table.page.browser.setGamepads(&wrong));
    wrong[1].device = 8;
    wrong[1].axes[0] = 1.5;
    try testing.expectError(error.InvalidArgument, table.page.browser.setGamepads(&wrong));
    wrong[1].axes[0] = std.math.nan(f64);
    try testing.expectError(error.InvalidArgument, table.page.browser.setGamepads(&wrong));
    wrong[1].axes[0] = 1;
    wrong[1].button_count = 129;
    try testing.expectError(error.InvalidArgument, table.page.browser.setGamepads(&wrong));
    wrong[1].button_count = 128;
    try table.set(&wrong);
}

test "what is no gamepad is refused" {
    try helpers.onFreshThread(noGamepad);
}
