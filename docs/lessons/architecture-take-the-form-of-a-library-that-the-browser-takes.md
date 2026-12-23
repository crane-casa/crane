# Architecture: Take the form of a library that the browser takes

**Date**: 2026-12-22
**Lesson**: Where an engine library offers its embedder two forms of one thing, take the one the browser takes: the other is not tried at its limits, and may end the process there.

**Why**: V8's inspector gives a session its messages as JSON text, or in its library's binary form. The text is the convenient one, and it is what the examples for embedders use. Chrome's sessions take the binary form and write the text themselves. So V8's own writer of the text runs in no browser, and what it does with a message past its limit is met by embedders alone.

**What Happened**: The writer stops at 300 levels, V8 makes a value by value of up to 1,000, and the step between the two is `CHECK(ConvertCBORToJSON(...).ok())`, which a release has too. Any DevTools client that read a value of 299 levels ended the whole browser (GitHub #845). A script that reads a page as `{tag, children: [...]}` gets there on a page of 150 elements in one another, and a page that logs a nested array did it to the agent that asked for the message. It was found by reading V8's limits for another issue (#841), not by a test: every test's value was shallow. In V8 13.6 the same line was a `DCHECK`, so an update had turned a lost message into a crash without a word.

**Fix**: The session is made with the saved state `{"use_binary_protocol":true}`, as if it had once been spoken to in the binary form, and the adapter writes the text by a loop with one bit for each value it is in (src/runtime/engines/v8/inspector_json.zig). The text is the same byte for byte. To prove that, a scratch build called V8's own writer beside the new one on every message of the DevTools tests, on random messages and on random doubles.

**Takeaway**: **Before you use a library's convenient form, look at what the browser uses, and read what the convenient one does past its limits in a release build. A `CHECK` on the result of a step that can fail is the process's end, given the right page.**
