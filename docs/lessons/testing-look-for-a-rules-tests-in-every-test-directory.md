# Testing: Look for a rule's tests in every test directory

**Date**: 2026-12-23
**Lesson**: Before a change of a rule is handed in, grep the names that the rule goes by over all of `tests/`, not over the directories that the change is in.

**Why**: One rule of the browser is held by several hosts' tests: the unit tests of `src`, DevTools, WebDriver, the C API, MCP. Each knows it by a name of its own.

**What Happened**: What a page asks for while the user's address loads no longer ends that address (GitHub #985). The tests in `tests/html` and `tests/devtools` were brought to the new rule and passed. `tests/c_abi` held the old one in three cases, by the name `CRANE_EVENT_NAVIGATION_ABORTED`, and nobody had looked there: they failed hours later, in the joined tree of a whole batch, on macOS.

**Fix**: `grep -rn "aborted\|ABORTED\|navigationFailed" tests/` with each host's own name of the thing, before the tests are run. Then run the directories that answer.

**Takeaway**: **A changed rule is tested wherever a host tells of it: search all of `tests/` by the names that the hosts use.**
