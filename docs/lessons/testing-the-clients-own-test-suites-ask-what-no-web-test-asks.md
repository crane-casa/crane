# Testing: The clients' own test suites ask what no web test asks

**Date**: 2026-12-26
**Lesson**: Playwright's, Puppeteer's and chrome-devtools-mcp's own tests, run with Crane in Chrome's place, found in one morning nine faults that no run of WPT had shown and that Crane's own protocol tests had not thought of. A client's suite asks for what the client does with an answer.

**Why**: WPT asks for what the specifications say, and a protocol test of ours asks for what we believed that a client sends. Between the two lies the chain: the client asks the page something, reads the answer its own way, and acts on it. `event.which` is a line in UI Events that no file of WPT reads; jQuery UI, page.js and CodeMirror 5 begin with it. `hasBrowserHandler: false` was a true sentence by the schema, for Crane has no window that shows a dialog; DevTools' own code answers no to a dialog that comes with it.

**What Happened**: On the day of 0.2's freeze 1.9 million subtests of WPT and more than a thousand tests of the protocol passed. The three suites (5,285, 1,674 and 2,397 tests) ran on the batch's join, on the last nightly and on 0.1.0. They found: `which` 0 for every mouse event, so that a draggable, a sortable, a router's links and an editor did nothing (#1673); a component named before the button in its shadow tree, so that no button with slotted text could be clicked (#1677); a dialog answered no before the agent could (#1686); a client's world given null for the service workers of a site, so that a saved state could not be loaded there (#1647); an element without a box that could not be scrolled to (#1687); the first change of a page's size, which it did not hear of (#1689); the same icon asked for by every page (#1678); a permission that a client grants and `permissions.query()` does not know (#1679); a worker that says it is on line when its page is not (#1688).

**Fix**: Before a release, and when a batch changes input, the protocol's answers or the lookup of elements:

1. Run the suites with the tag that they were released with, unchanged. Playwright: `CRPATH=<browser> npx playwright test --config=tests/library/playwright.config.ts --project=chromium-library --project=chromium-page --reporter=list,json`. Puppeteer: `BINARY=<browser> node tools/mocha-runner/bin/mocha-runner.js --test-suite chrome-headless --save-stats-to <file>`. chrome-devtools-mcp: `PUPPETEER_EXECUTABLE_PATH=<browser> node --test` over its built tests.
2. Run the same tests with Chrome on the same host, and with Firefox and WebKit where the suite has them. What Chrome fails there too is the host's (no sandbox, no fonts, no X server).
3. Compare with the last nightly first (what got worse holds the batch up), then with the last release, then sort what is left by its cause and not by its file. Put aside what a known issue names: pictures, extensions, frames as processes of their own.
4. Make each cause a page of ten lines and ask all the browsers with it before calling it a finding. Some are the suite's own: a test that wants a fault that its Chrome had, or a version number of Chrome's.

**Takeaway**: **Run the test suites of the programs that drive the browser, with each browser beside it, before every release: the specification's tests say whether an answer is right, and a client's own tests say what comes of it.**
