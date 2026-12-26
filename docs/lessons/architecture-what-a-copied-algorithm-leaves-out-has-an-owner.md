# Architecture: What a Copied Algorithm Leaves Out Has an Owner

**Date**: 2026-12-26
**Lesson**: When Crane takes over a browser's algorithm without one of its parts, that part gets an issue that says who is unprotected until it is there.

**Why**: A comment that lists what is missing is written by somebody who knows, and then nobody reads it. The list does not say which of its lines is a convenience and which is a lock.

**What Happened**: On December 6 Crane took over Chrome's verifier of certificates. The file said at its top what Chrome has beside it and Crane "does not (yet)": fetching a missing certificate, CRLSets, Certificate Transparency, policies. One issue had them all (GitHub #188), as conformance, for a later version. The first of them is a convenience. The second is a list of keys that nobody should trust, and 109 of them stand in a file of Chromium's source: no download, no server, one function that asks it (GitHub #1609). Firefox has 947 such entries in its program, and Safari asks macOS, which has a database of them. Only Chrome had been looked at, so the part looked like a habit of Chrome's. That all three have one says what it is. It was found three weeks later, by somebody who read the history of the library for another reason.

**Fix**:

1. When an algorithm is taken over in part, write one line for each part that is left out: what happens to a user without it.
2. A part that protects somebody is a bug of its own, with its own priority, and no row in a list of wishes.
3. Look at what the other two browsers have in the same place. What all three have is no extra.
4. Look whether a small piece of it can come along at once. Here it was one file.

**Takeaway**: **"Does not (yet)" in a comment is a list of holes. Say who falls into each, and give it an owner.**
