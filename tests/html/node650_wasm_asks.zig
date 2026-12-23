//! What a script asks of its realm's WebAssembly, for node650_wasm_record_test.zig and node650_wasm_worlds_test.zig.

/// `asks()` says 'own', or names what WebAssembly gave that is not of the function's own realm. A function's realm is the
/// one whose Array.prototype it falls back to as a NewTarget with no prototype (GetFunctionRealm; a bound function has
/// none of its own). No backquote, no backslash: a script may hold it as a template.
pub const source =
    \\globalThis.asks = () => {
    \\  const bytes = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]), F = function () {}; F.prototype = 1;
    \\  const isOwn = (C) => Object.getPrototypeOf(Reflect.construct(Array, [], Function.prototype.bind.call(C))) === Array.prototype;
    \\  const { Module, Memory } = WebAssembly;
    \\  const found = {
    \\    'Module': isOwn(Module), "Module.prototype's constructor": Module.prototype.constructor === Module,
    \\    'Memory': isOwn(Memory), "Memory.prototype's constructor": Memory.prototype.constructor === Memory,
    \\    'the prototype for a NewTarget with none': Object.getPrototypeOf(Reflect.construct(Module, [bytes], F)) === Module.prototype,
    \\    'new Module()': Object.getPrototypeOf(new Module(bytes)) === Module.prototype,
    \\  };
    \\  return Object.keys(found).filter((name) => !found[name]).join(', ') || 'own';
    \\};
    \\
;
