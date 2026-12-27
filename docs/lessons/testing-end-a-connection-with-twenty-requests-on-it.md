# Testing: End a connection with twenty requests on it, in each of the ways it can end

**Date**: 2026-12-26
**Lesson**: A repair for a request whose HTTP/2 connection ends was right for one request, and wrong for the second to the twentieth. Ask it of many requests at once, and end the connection by TLS, by TCP and by a reset, on Linux and on macOS.

**Why**: A client library that began with one request for each connection keeps its marks and its errors on the connection. The first request that meets the end of it is treated well, and leaves something behind that the others then stumble over.

**What Happened**: GitHub #1669. A server that ended a kept HTTP/2 connection made the next request fail, and curl's fork learned to send it again. The tests with one request passed on both systems. With more, each new way showed another fault:
- curl marked the connection as "about to be sent again" when the first request was. The others on it then ended without an error and without a response: status 0, no body. The page would have taken that for an answer. Linux passed, because there the other request was looked at first.
- The end of the first request wanted to say goodbye to its stream on the closed connection. That failed, and the failure was the error of all requests after it: 18 of 20 on macOS.
- With TCP's end and no word from TLS, the read failed for the first, and the same 18 of 20 failed on Linux.

**Fix**:
1. The mark is the request's (curl fork 7bbf8755), nothing is sent on a connection that has ended, and a read that failed ends it for all of them (a6820c3a).
2. tests/fetch/kept_connection_ends_test.zig: twenty requests that wait, three endings, and all twenty answered over one new connection.

**Takeaway**: **One connection has many requests. Test its end with twenty of them, in every way that it can end, and count the answers and the new connections.** And let a test say what error it wants: `err != null` was the line that caught an answer without a status.
