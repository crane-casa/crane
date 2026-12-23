# WPT: A tentative file can be the only test of what every browser does

**Date**: 2026-12-23
**Lesson**: Where the standard's text and the browsers are known to differ, upstream's test of what the browsers do is `.tentative`, and our worklist leaves it out. Before you write an algorithm from its text, list the tentative files beside its tests and ask the browsers what they hold.

**Why**: The worklist leaves tentative files out because most test a proposal. Some test the opposite: long settled behaviour that the text does not say yet, with an open issue as their `rel=help`.

**What Happened**: HTML's "navigate" ends the navigation in flight before it sees that an address is a script. Crane did as it says, and `<a href="javascript:void(0)" onclick="location.href = '/next'">` went nowhere: one of the commonest links there are, a search form with such an action, and an agent's click on either (GitHub #954). whatwg/html#2590 has said since 2017 that the step is not what the web needs, and `javascript-url-abort-return-value-undefined.tentative.html` holds what all three browsers do. Every file of our worklist passed.

**Fix**:
1. `ls <the area's directory> | grep tentative`, and read the `rel=help` of each: an open issue about the text, and not a proposal, is a warning.
2. Ask Chrome, Firefox and Safari for the common page, not for the test's page: a click, a handler, a form.
3. A departure from the text gets its row in docs/deviations.md, and tests of our own hold it, for the worklist does not.

**Takeaway**: **Green over the whole worklist says that we do what upstream has settled. Ask what it has left open.**
