//! What V8 writes in the processor's streaming mode (GitHub #1354). From 192
//! bytes Uint8Array.prototype.toHex runs in it on a Mac that has SME2 (V8's
//! src/objects/simd.cc), with routines of clang's own runtime library, which
//! scripts/build-v8.sh takes along in librust_v8.a ("THE COMPILER'S RUNTIME").

const rounds_lib = @import("handle_rounds.zig");

test "a Uint8Array in hexadecimal and back, at the lengths about which V8 changes how it writes it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://hex.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\[0, 1, 15, 16, 17, 63, 64, 65, 191, 192, 193, 255, 256, 1000, 4099].filter((length) => {
        \\  const bytes = Uint8Array.from({ length }, (_, i) => i * 7 + 3);
        \\  const text = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
        \\  return bytes.toHex() !== text || String(Uint8Array.fromHex(text)) !== String(bytes);
        \\}).join()
    , "");
}
