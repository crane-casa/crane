# Architecture: What a tool has of a page across a command is its own

**Date**: 2026-12-26
**Lesson**: A tool of the MCP server that asks the page something hears, while it waits for the answer, everything else that the page says. What the server keeps of the page is changed by that: whatever the tool still needs of it after the command is a copy, or is looked up again by its id.

**Why**: `Client.call` is no function call. It serves the page's events until the answer comes, and the events go to the server's records: a message takes the place of the oldest, a new document lets go of the last one's scripts, a session that is over takes its id with it. A pointer into those records is good until the next `call`, `pump` or `waitUntil`, and nothing in its type says so.

**What Happened**: Random valid tool calls found, once in 320 runs, the console tool writing down a message that was not there any more (GitHub #1851). Reading all tools for the same thing found it in six more places: the list of messages with their stack traces; a request whose body is waited for, where the wait itself read the freed record at each turn; a script whose text is fetched, into whose place the text was then written; the URL of a script while another script's source map is waited for; the id of the page's second session in three tools; and the first tool on a page, which took that id again after each command, whether it was still there or not. None had a test: a test's page says nothing while a tool works.

**Fix**:
1. The collector gives a copy (`Collector.copyOf`, over `collectors.copyIn`, which copies every field that the type has or does not compile).
2. The session of the page's scripts is asked for as a copy (`Page.universe`).
3. A script is found by its id after each command (`logpoints.State.scriptById`).
4. A wait asks for the record by its id at each turn, and says what it means that it is gone: nobody will say any more whether the body is whole, so no part of it is given as the whole.
5. The test puts itself between the client and its events and lets the page speak at the one point where it hurts (`tests/devtools/cmds1_mcp_records_test.zig`): each run has the same order, and no page has to be found that is fast enough.

**Takeaway**: **Behind a wait that serves events, nothing that events change is where it was: copy it before, or look it up by its id after.**
