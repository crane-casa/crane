# Testing: A port in use is still given to a connection, and TCP connects a socket to itself

**Date**: 2026-12-23
**Lesson**: A connect() to a port of the same machine where nothing listens is answered now and then: Linux may give the client that very port as its own, and a socket that connects to its own address is connected, to itself. Bind the port you hold, and take a connection whose own address is the address you asked for as no answer.

**Why**: "In use" has two meanings. No listener and no bind() is given a port that a socket has, but a connect() that leaves the choice to the kernel may get a port that only connections use, as long as the four addresses differ. A port that some socket was bound to by bind() is given to no connect(). macOS refuses a socket's connection to itself (EINVAL), so only Linux shows it.

**What Happened**: GitHub #969. A test held its port as one end of a live connection, because a port that is merely free is soon somebody else's (#859). `checkExistingServer()` then found a server on it, once in some 600 runs: 14,000 ports, twenty probes a run.

**Fix**: `RefusingPort` (tests/support/loopback_listener.zig) binds its end before it connects it, and `WptServer.isServerReady` compares the connection's two addresses. The test does not wait for the one in 14,000: `IP_LOCAL_PORT_RANGE` (Linux 6.3) gives a socket a range of one port to choose from.

**Takeaway**: **A probe of the own machine is answered by itself unless you look whose address answered; and to hold a port against everyone, bind it.**
