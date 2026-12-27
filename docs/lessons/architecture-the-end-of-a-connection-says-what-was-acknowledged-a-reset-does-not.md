# Architecture: The end of a TCP connection says what the other side had taken, a reset does not

**Date**: 2026-12-26
**Lesson**: Whether a POST may be sent again after its connection ended can be read from the socket: nothing of it acknowledged as the end came means that the server cannot have acted on it. Read it before the socket is closed, only after an end and never after a reset, and never through a proxy.

**Why**: A server closes an idle connection at any moment, and a request may be on its way just then. RFC 9110 9.2.2 allows a client to repeat a POST only when it knows that the first one was never applied. Chrome and Firefox do not know, and repeat it: a server that had read it has it twice. Safari does not repeat it, and the user sees an error that was not needed. TCP knows more than either uses: the server's FIN carries its last acknowledgement.

**What Happened**: GitHub #1669. The question goes through the platform (src/platform/kit/curl/send_queue.zig): Linux has the connection's state in TCP_INFO and the unacknowledged bytes in SIOCOUTQ, macOS the state in TCP_CONNECTION_INFO and the bytes in SO_NWRITE. Three things that look like an answer are none:
- After a reset the system empties the queue, so "nothing is unacknowledged" is what a POST looks like that was never read, too. The state says so: the connection is not in ESTABLISHED or CLOSE_WAIT any more, and the answer is "unknown".
- Behind a proxy the acknowledgement is the proxy's.
- On macOS a socket's send does not heed MSG_DONTWAIT: a test that filled a connection with it hung there and passed on Linux. O_NONBLOCK works on both.

**Fix**: `unacknowledged` answers with a number or with null, and null means that the POST is not sent again. The page hears an error, as in Safari.

**Takeaway**: **When a protocol cannot say whether something was done, ask the layer below before you guess, and let "unknown" be an answer of its own that takes the safe side.**
