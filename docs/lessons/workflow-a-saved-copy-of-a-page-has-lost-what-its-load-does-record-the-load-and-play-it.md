# Workflow: A saved copy of a page has lost what its load does: record the load and play it

**Date**: 2026-12-25
**Lesson**: A copy of a page's tree says what its layout and its styles cost. What the page does while it loads - its scripts, its events, its frames - is not in it. One recorded load, served again by a proxy, has all of that, and a client that asks the page for `1 + 1` the whole time says when its thread gave no answer.

**Why**: A copy is taken when the load is over, and scripts and frames are left out so that it opens without the network. Every cost that depends on them is gone from it, and nothing in the copy says so.

**What Happened**: A page of 3,607 shadow trees kept a client waiting for up to 13 seconds (GitHub #1121). Three batches worked from a copy of its tree, and by its counts Crane came to Chrome's. The page itself kept its client waiting as before. At the end of each `<style>` element's load event the document asks which frames it has, and found them by a walk over every node of every tree: 3,632 walks over 22,000 elements, 87 percent of the thread's cycles. The copy had no frame, and a document without frames does not walk. One recorded load showed it in the first profile.

**Fix**:

1. Load the page once in Chrome over the DevTools pipe with `Fetch.enable` at the response stage, in every frame and worker (`Target.setAutoAttach`), and save each answer's status, headers and body. Once, since sites answer a second load with another page or a wall.
2. Serve the record from a small proxy with a certificate made for the run, by SOCKS5: the answer to an HTTP proxy's CONNECT is HTTP too, and Crane took it for the site's own (GitHub #1288). Chrome takes `--proxy-server` and `--ignore-certificate-errors`, Crane `--proxy-server` and `--accept-insecure-certs`. The same address asked again gets its answers in their order; what is not in the record gets 404 and a line in a log, which has to stay short.
3. Send `Runtime.evaluate` of `1 + 1` every 20 ms from the navigation on. Keep the longest waits and when each began, beside `load` and `DOMContentLoaded`, for both browsers.
4. Before any figure, compare what both browsers asked the proxy for, and how many elements each has at the end. A script that never came makes a load fast: behind the HTTP proxy Crane asked for 83 addresses where Chrome asked for 187, and its `load` came as early as Chrome's.
5. Record cycles, not instructions, of the page's thread meanwhile: a walk over memory that is not in the cache is worse than its instructions say. Then ask who calls the function at the top.

**Takeaway**: **When a real page is slow and its copy is not, what is left is in what the page does, not in what it is. Record one load, play it back, and profile the thread while a client waits.**
