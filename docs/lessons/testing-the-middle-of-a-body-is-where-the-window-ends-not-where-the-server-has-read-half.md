# Testing: The middle of a body is where the window ends, not where the server has read half

**Date**: 2026-12-26
**Lesson**: A test that does something "in the middle" of an upload has to hold the client there, with the protocol's own window. How much the sockets take at once differs between systems, and the client may be done before the server has read half.

**Why**: A connection on the loopback buffers what its sockets allow. What the server has read says nothing about what the client has left to send.

**What Happened**: A test's server changed its TLS keys once it had read half of an upload of 2 MB. The test asked that the client change its own keys in answer. A client owes that only before the next byte that it sends (RFC 8446 4.6.3). On macOS the test passed 15 of 15 times. On Linux it failed every time, and looked like a client that does not answer. strace, run on the program that had failed, showed the order: when the server wrote its message, after 1,068,281 bytes, the client had already sent all of its 2,101,980.

**Fix**: The server speaks HTTP/2 and gives the stream a window of half the body. When that half has come it sends its message, and only then opens the window for the rest (tests/fetch/upload_beside_waiting_test.zig, `KeyUpdateServer`).

**Takeaway**: **Hold the other side where the test needs it by the protocol: a window, or an answer that is kept back. How far one side has read is no such hold. And a test that has run on one system has not been run yet.**
