# Debugging: Zig's UTF-8 iterator ends the process at half of a surrogate pair

**Date**: 2026-12-26
**Lesson**: A string of script's is WTF-8, and `std.unicode` reads UTF-8: read it with `infra.wtf8.codePoints`.

**Why**: Script's strings are 16-bit units, and any of them may be half of a surrogate pair. Crane keeps such a half as its three bytes (ED A0..BF xx), which is
no UTF-8. `std.unicode.Utf8Iterator.nextCodepoint` is `utf8Decode(...) catch unreachable`: right for a text that was validated, and a panic for any other, in
ReleaseSafe as well, which the release crane is.

**What Happened**: `parseLegacyColor` walked a colour attribute with `Utf8Iterator`. Its comment said that "invalid UTF-8 never reaches here from a DOM string".
`document.body.bgColor = '\ud800'` and one question for a style closed the browser, with every tab in it (GitHub #1761); `<font color>` did so in 0.1.0. No
test had such a string. A page that calls the interfaces of the platform at random, with `'\ud800'` among its 60 words, met it once in 3,000 pages of 2,000 calls
each. With half of a pair in every fourth word it was once in 240.

231 uses of std.unicode's functions were read for the same thing. None ended the process, but each caller of `Utf8View.init(text) catch ...` had made up an answer
for the case: a length in bytes, a text that is not cut, a font family that is not equal to itself, a name that is written without its escapes.

**Fix**:

```zig
var points = infra.wtf8.codePoints(text);
while (points.next()) |point| { ... }   // 0xD800 to 0xDFFF is half of a pair; a byte that begins nothing is U+FFFD
```

`codePointLength`, `firstCodePoints`, `codeUnits`, `codeUnitLength` and `order` (Infra's "code unit less than") are beside it. `zig build lint-code-points` counts the
places that still ask std.unicode.

**Takeaway**: **"This string is valid" is a claim about who wrote it. Script writes any 16-bit unit, so a reader of its strings takes all of them; and a random
page finds such a case as often as its words hold one: give it many odd ones.**
