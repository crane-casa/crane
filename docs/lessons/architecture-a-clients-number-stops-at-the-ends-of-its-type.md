# Architecture: A client's number stops at the ends of its type

**Date**: 2026-12-26
**Lesson**: `@intFromFloat` and `@intCast` say "I know that this fits". Of a number that a client says nobody knows it, so it is refused where it is read, or stops at the ends of its type where it is used.

**Why**: A safe build checks both conversions and ends the process at a number that their type has no room for, and the release crane is a safe build. What a script says of a number has gone through Web IDL's conversions, which wrap it, clamp it or refuse it. What a client of the DevTools protocol, of the MCP server or of WebDriver says has gone through a JSON parser, and that lets `1e308` through where a width is asked for. `1e400` too: Zig's parser makes an infinity of it, and of the text `"nan"` a NaN, where a number is wanted.

**What Happened**: A client that says random commands with random numbers ended the browser at `Log.startViolationsReport`, at `Input.dispatchKeyEvent` and at `Emulation.setDeviceMetricsOverride` (GitHub #1860). The code had some ninety such conversions, in the domains, in the MCP server's tools and in WebDriver. Two of the three crash reports named the right line. The third one named the wheel, which has no fault: a key's code did it, whose cast is in the same function, and an optimized build keeps one call of the panic for all of a function (debugging-a-merged-panic-call-names-no-check-give-each-check-a-callee-of-its-own.md). The commands that were on their way said which it was.

**Fix**:
1. Read in one place, as the reference reads: src/devtools/params.zig refuses an `integer` that is no int32 and a `number` that is not finite, as Chrome's generated parsers do. Ids that the server gives out must come back, so a test holds them to 32 bits too.
2. Used with `std.math.lossyCast`, which stops at the type's ends, as Chrome's `base::saturated_cast` does.
3. Asked of all: tests/devtools/cmds1_numbers_test.zig takes the commands and tools from what the server says of itself, and gives each number of each one the edges of its kind. A new command is in it by itself.
4. `zig build lint-client-numbers` keeps both conversions away from what a client says.

**Takeaway**: **A conversion that ends the process is a claim about who said the number. Where a client said it, the claim is false: refuse it at the door, or stop at the end of the type.**
