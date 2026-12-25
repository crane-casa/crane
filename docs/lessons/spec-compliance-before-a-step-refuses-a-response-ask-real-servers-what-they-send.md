# Spec Compliance: Before a step refuses a response, ask real servers what they send with it

**Date**: 2026-12-24
**Lesson**: A step that reads a response's own headers in order to refuse it can refuse what the largest servers send every day; no test says so, and one request does.

**Why**: The specification reads a set of flags that several sources fill. A test fills it from one of them, the frame's attribute, and passes. A real response fills it from another, its own header, which the author of the step may not have had in mind.

**What Happened**: HTML's "attempt to populate the history entry's document" step 5.5.2 forbids a download when the final sandboxing flag set forbids downloads, and that set has the flags of the response's own `sandbox` directive (GitHub #707). Crane followed it, and every test passed. GitHub sends `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox` with every archive that it serves, so no archive of GitHub could have been downloaded. Chrome, Firefox and Safari read the frame's flags alone.

**Fix**:
1. When a step refuses a response for what its headers say, list the headers that reach it.
2. Ask two or three well-known servers for a response of that kind (`curl -sI`, following redirects), and run the step over what they send.
3. Where the step would refuse them, read the three browsers, and ask for a ruling with the headers in the question. The test then sends those headers, not simpler ones.

**Takeaway**: **A step that refuses a response for its headers is checked against the headers that well-known servers send, before any test of the step's own.**
