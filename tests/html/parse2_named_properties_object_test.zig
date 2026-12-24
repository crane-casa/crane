//! A window's named properties object, the prototype of Window.prototype, refuses a definition, a deletion and an assignment, of any
//! key: its [[DefineOwnProperty]] and [[Delete]] return false (WebIDL 3.7.4.2 and 3.7.4.3), and its [[Set]] is ordinary, which ends in
//! the first. So Reflect's functions answer false, sloppy code goes on, and strict code and Object.defineProperty throw a TypeError.
//! Crane's threw it for everyone, and took a symbol (GitHub #400).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn refusals() !void {
    const page = try Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const failures = [];
        \\  document.body.innerHTML = '<div id=a></div><div id=0></div>';
        \\  const [a, zero] = document.body.children, object = Object.getPrototypeOf(Window.prototype), fresh = Symbol('fresh');
        \\  const same = (what, got, want) => { if (got !== want) failures.push(what + ' is ' + String(got)); };
        \\  const throws = (what, run) => {
        \\    try { run(); } catch (error) { return same(what + ' throws', error.constructor, TypeError); }
        \\    failures.push(what + ' throws nothing');
        \\  };
        \\  const answers = (what, run, want) => { try { same(what, run(), want); } catch (error) { failures.push(what + ' throws ' + error.name); } };
        \\  const sloppySet = new Function('o', 'k', 'o[k] = 1; return "went on"'), sloppyDelete = new Function('o', 'k', 'return delete o[k]');
        \\  const strictSet = new Function('o', 'k', '"use strict"; o[k] = 1'), strictDelete = new Function('o', 'k', '"use strict"; delete o[k]');
        \\  for (const key of ['a', 'b', 0, 1, fresh]) {
        \\    const name = String(key);
        \\    for (const descriptor of [{}, { value: 1 }, { get() {} }]) {
        \\      answers('Reflect.defineProperty ' + name, () => Reflect.defineProperty(object, key, descriptor), false);
        \\      throws('Object.defineProperty ' + name, () => Object.defineProperty(object, key, descriptor));
        \\    }
        \\    answers('Reflect.set ' + name, () => Reflect.set(object, key, 1), false);
        \\    answers('sloppy = ' + name, () => sloppySet(object, key), 'went on');
        \\    throws('strict = ' + name, () => strictSet(object, key));
        \\    answers('Reflect.deleteProperty ' + name, () => Reflect.deleteProperty(object, key), false);
        \\    answers('sloppy delete ' + name, () => sloppyDelete(object, key), false);
        \\    throws('strict delete ' + name, () => strictDelete(object, key));
        \\  }
        \\  // The object as it was, and extensible as ever.
        \\  same('a', object.a, a), same('0', object[0], zero), same('b', object.b, undefined), same('1', object[1], undefined), same('fresh', object[fresh], undefined);
        \\  same('its keys', Reflect.ownKeys(object).map(String).join(), 'Symbol(Symbol.toStringTag)');
        \\  same('Object.isExtensible', Object.isExtensible(object), true);
        \\  same('Reflect.set of its tag', Reflect.set(object, Symbol.toStringTag, 'x'), false);
        \\  same('its tag', Object.prototype.toString.call(object), '[object WindowProperties]');
        \\  // An object that inherits it takes a property of its own, as a window does.
        \\  const heir = Object.create(object);
        \\  heir.a = 1, heir[0] = 2, heir[fresh] = 3;
        \\  same('an heir', [heir.a, heir[0], heir[fresh]].join(), '1,2,3');
        \\  const receiver = {};
        \\  answers('Reflect.set with a receiver', () => Reflect.set(object, 'a', 5, receiver), true);
        \\  same('the receiver', receiver.a, 5);
        \\  window.a = 7, window[fresh] = 8;
        \\  same('window.a', window.a, 7), same('window[fresh]', window[fresh], 8), same('a still', object.a, a);
        \\  return failures.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "parse2 named properties object: a definition, a deletion and an assignment are refused, and throw where the operation throws" {
    try helpers.onFreshThread(refusals);
}
