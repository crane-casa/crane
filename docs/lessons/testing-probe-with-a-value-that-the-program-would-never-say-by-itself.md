# Testing: Probe with a value that the program would never say by itself

**Date**: 2026-12-26
**Lesson**: A table of what four browsers send for a header was right in each cell and hid three faults of ours: the value that was given was the one that the browser says anyway, the page had no value of its own beside it, and two lines of one name read like one.

**Why**: A probe answers the question that its input asks. An input that agrees with the default proves nothing when it comes back, an input that meets nothing of the browser's own says nothing of what happens when they meet, and a client that joins repeated lines (Node's `request.headers`, most header maps) shows "a; b" for a fault and for a feature alike.

**What Happened**: GitHub #1706, #1752, #1753. A client's headers had to reach a WebSocket's handshake, and the question was which of them a browser lets through.

1. The first table gave `Cookie: c=1` to a page without cookies. Crane's page and `fetch()` sent it, as Chrome 160 and Firefox 162 did, and the row was taken as "Crane does as they do".
2. The reviewer asked for one more case: the client's cookie beside one that the page has. Now Crane sent both, in two lines, where RFC 6265 allows one; no browser did. The same was true of `Origin` in a POST, of `sec-ch-ua` and of `Sec-Fetch-*`.
3. The row `Sec-Fetch-Site: cross-site` said that Crane's socket sent `cross-site`. It was not the client's: the build under test sent no client's header with a socket at all. Every socket of Crane's said `cross-site`, to its own page's server too, in the release as well, and the probe had been given the one value that could hide it.

**Fix**: For each input ask three times: with a value that the program would never say by itself (`Sec-Fetch-Site: x`), without the input (what does it say alone?), and with the program's own value there (a cookie in the jar, a POST that has an Origin). Count the lines as they are on the wire (`request.rawHeaders` in Node, the request's own text), and assert one line of the name, not that the value is among them (`expectHeader` in tests/devtools/page_events.zig).

**Takeaway**: **Probe with a value that the program would never say by itself, and with its own value beside it, and count the lines: three faults of a request's headers stood in a table that looked right.**
