# Architecture: Test each thing that a saved state is to bring back - an engine may leave some of it to you

**Date**: 2026-12-23
**Lesson**: A state that another component saves holds what that component keeps, not what our own comment says of it. For each thing a saved state promises to bring back, one test takes it up again and uses it.

**Why**: V8 used to keep a debugger session's breakpoints by URL in the state it saves of the session. Since then it leaves them to the embedder, which hands them to the next session (`V8EmbedderState::urlBreakpoints`), and Chrome's browser process keeps them. The state is an opaque block of bytes and V8 says nothing of what is missing, so a caller that hands it back gets a session that works, without the breakpoints.

**What Happened**: Our engine protocol said that `inspectorSessionState` has "what is enabled, breakpoints, settings". The tests of it (GitHub #420, a crashed tab's session) took up Runtime and a binding, and never a breakpoint. So a client's breakpoints were gone after each crash (GitHub #900). Lane str652 then used the same state for the back/forward cache, where a session goes over to the next page's inspector group at every navigation that keeps a page: two older tests of the MCP server's logpoints failed, and only they showed it.

**Fix**: The adapter keeps the breakpoints itself and puts them beside V8's state (`src/runtime/engines/v8/inspector_breakpoints.zig`). The test (`tests/v8/crash420_inspector_state_test.zig`, "#900") takes each kind of them up again - by URL, by regular expression, by hash - in scripts that are there already and in those that come, and shows that a removed one stays away.

**Takeaway**: **Whatever a comment says a saved state holds, a test takes it out again and uses it, one thing at a time; and read the engine's connect signature at each upgrade, for what it now asks of you.**
