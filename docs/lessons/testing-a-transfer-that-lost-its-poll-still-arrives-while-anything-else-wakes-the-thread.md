# Testing: A transfer that lost its poll still arrives while anything else wakes the thread

**Date**: 2026-12-26
**Lesson**: An upload that is no longer polled for sending looks healthy as long as the server talks. To ask whether a transfer goes on by itself, let the server say nothing: a window larger than the body, and the other request's answer held back.

**Why**: One network thread serves every transfer, and each time it wakes all of them run. A transfer whose own readiness nobody waits for goes on with whatever wakes the thread: a window update, another answer, a timer. A test in which any of these happens passes for the wrong reason.

**What Happened**: GitHub #1633. curl keeps one note for a whole TLS connection, "needs to read" (lib/vtls/vtls.c `Curl_ssl_adjust_pollset`, `io_need`), and every read that found nothing set it. While it stood, curl had the socket polled for reading only, for every transfer on the connection. A page's upload beside a request that waited for its answer stopped at some hundred kilobytes. 0.1.0 had it, and no test showed it:
- against a server that opens windows of 64 KB, an upload of 2 MB took 8 ms alone and 6 ms beside the waiting request, because the server's window updates woke the thread again and again;
- with a window of 1 MB it took 6 ms alone, and was not there after 20 seconds beside the waiting request.

The only sign was a test about something else that sends twenty uploads at once. It failed in 1 of 15 runs on a busy host. The debugger, attached to the process while the test stood still, showed the cause in one look: an upload that wanted to send, open windows, nothing left in any buffer, and the note set.

**Fix**:
1. Crane's fork of curl leaves the note to a write that must read first (15853ffd).
2. tests/fetch/upload_beside_waiting_test.zig: its server gives each upload room for all of it at once and keeps every answer back until all have come, so nothing but the upload's own poll carries it. Two more count the thread's turns where an upload has to wait itself: a repair that polls too much would show there.

**Takeaway**: **Test each transfer against a server that stays silent, or the test asks only whether something woke the thread. And when a test stands still once in many runs, attach the debugger to the process that stands before changing anything.**
