# Architecture: What the first frame does first comes late for who acts at the load

**Date**: 2026-12-25
**Lesson**: Crane makes a page's styles, and tells its clients of them, in the page's frames. The browsers do both as the page loads too, so that whoever acts on the `load` event finds them done.

**Why**: A headless page needs no frame for itself, so what only a frame needs waits for one. But the load event is where pages and clients begin: a page starts its first transition there, a client asks its first question or goes on to the next page. What is done first in the first frame has not been done by then, and nothing says so. A change is part of the page's first style instead of a change to it, and what was to be told of a page that is gone is told to nobody.

**What Happened**: A page that took its loading screen away in its load listener never heard the `transitionend`, and the screen stayed over the page (GitHub #1378). A client that went from page to page at each load heard of no style sheet, and its CSS coverage was empty (GitHub #1407). Both looked like a race of the client's test, for once in six times the frame came first.

**Fix**: `styleAsItLoads` (src/dom/update_the_rendering.zig) does the style part of "update the rendering" as the parser ends, unless a sheet holds the page's first picture back, and before the load event. The first frame finds it done, and a count of the updates in a test says that it makes none of them again (tests/html/cmds1_load_styles_test.zig). A probe asked both browsers at which moments a change has its transition (wpt-results/lanes/cmds1/evidence/loadstyle/).

**Takeaway**: **Before you leave something to a frame, ask who acts at the load. Blink and WebKit update the styles as the parser ends, Gecko before the load event, and pages count on it.**
