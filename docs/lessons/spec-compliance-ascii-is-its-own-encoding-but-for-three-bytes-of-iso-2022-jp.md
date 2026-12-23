# Spec Compliance: ASCII is its own encoding, but for three bytes of ISO-2022-JP

**Date**: 2026-12-23
**Lesson**: A short way that says "this text is ASCII, so its bytes are the same in every encoding" is wrong for ISO-2022-JP: its encoder
answers U+000E, U+000F and U+001B with an error.

**Why**: Those three bytes switch the character set in ISO-2022-JP. Let through, a page could switch it for whoever reads the bytes, so the
encoder refuses them (Encoding, 12.2.2, step 2: "If ISO-2022-JP encoder state is ASCII or Roman, and code point is U+000E, U+000F, or U+001B,
then return error with U+FFFD"). In a URL's query the error is written `%26%2365533%3B`. Every other encoder gives ASCII back as it is.

**What Happened**: The URL parser got a way for URLs that need nothing done (GitHub #829). A query depends on the document's encoding only
where it holds something other than ASCII, and so a query of ASCII went the short way on every page. The tests compared both parsers in UTF-8
and windows-1252. Two upstream subtests failed when the whole worklist ran on the joined tree, after the hand-in:
encoding/iso-2022-jp-encoder.html, "iso-2022-jp encoder: SO/SI ESC", and url/percent-encoding.window.js, U+000E and "A" "with encoding
iso-2022-jp".

**Fix**: On a page that is not in UTF-8, a query that has one of the three is the state machine's (src/url/parser/plain_url_parser.zig,
`Reading`). The test runs both parsers over all 128 ASCII characters in all 40 encodings of the Encoding Standard, 5,120 URLs; tests/url with
it takes 0.4 s of processor time in a Debug build.

**Takeaway**: **When a table says for which inputs a short way holds, run it against the long way over the whole table: 40 encodings and 128
characters are few enough to ask all of them, and the one that differs is the one nobody would have picked.**
