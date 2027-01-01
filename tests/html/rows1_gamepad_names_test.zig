//! navigator.getGamepads() and the interfaces of the Gamepad API (GitHub #276), where the embedder has no gamepad.
const helpers = @import("edges_node_holders_helpers.zig");

fn withNoGamepad() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const pads = navigator.getGamepads();
        \\if (!Array.isArray(pads) || pads.length !== 0) throw new Error('an empty list, and not ' + pads);
        \\for (const [name, members] of Object.entries({
        \\  Gamepad: ['id', 'index', 'connected', 'timestamp', 'mapping', 'axes', 'buttons', 'vibrationActuator'],
        \\  GamepadButton: ['pressed', 'touched', 'value'],
        \\  GamepadHapticActuator: ['effects', 'playEffect', 'reset'],
        \\  GamepadEvent: ['gamepad'],
        \\})) for (const member of members) if (!(member in window[name].prototype)) throw new Error(`${name}.${member} is not there`);
        \\// No browser has the first, and only one the others, which it takes out.
        \\for (const name of ['touches', 'hand', 'pose', 'hapticActuators']) if (name in Gamepad.prototype) throw new Error(name);
        \\if (new GamepadEvent('x').gamepad !== null) throw new Error('an event of no gamepad');
        \\if (new GamepadEvent('x', { gamepad: null }).gamepad !== null) throw new Error('an event of no gamepad, which says so');
        \\try { new GamepadEvent('x', { gamepad: {} }); throw new Error('no TypeError'); } catch (e) { if (!(e instanceof TypeError)) throw e; }
    );
}

test "the Gamepad API is there, and its list is empty with no gamepad" {
    try helpers.onFreshThread(withNoGamepad);
}
