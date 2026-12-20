# Testing: A "#" in a data: URL test page cuts its script

**Date**: 2026-12-20
**Lesson**: A data: URL's body ends at its first "#": everything after it is the URL's fragment. A test page written inline as `data:text/html,...` that uses "#" in its script (a selector, a fragment, `'#ran'`) loads with its script cut off at that character and runs nothing. Write the character as `%23`. The data: URL processor percent-decodes the body, so the document still reads "#".

**Why**: The URL parser splits a fragment off any URL, data: ones included (URL Standard, "fragment state"). The data: URL processor reads only the URL without its fragment (Fetch, "data: URL processor" step 2: "Let input be the result of running the URL serializer on dataURL with exclude fragment set to true"). The page is still served, but its script stops mid-statement: a syntax error, with nothing in the test's output.

**What Happened**: Lane reload684's first red (GH #684) checked a URL marker, `history.replaceState(null, '', '#ran')`, which the page sets from a task it queues at load. The tests failed at the red commit for the wrong reason. The page's script ended at `'`, so no marker was ever set. The URL the test read back was the original URL, with its "fragment" (the rest of the script) serialized with `%20` for its spaces, which no longer matched the string the test navigated to. The failure looked like an ordering result. Only the `found:` line showed the fragment.

**Fix**: Write `'%23ran'` in the data: URL, and say why in a comment beside the page. Check a new red's `found:` output before trusting it: a red has to fail for the reason the test names.

**Takeaway**: **In an inline data: URL test page, write every "#" as %23, or the page's script ends at it. Read a red's found value before you call it red.**
