# Spec Compliance: Ask a browser with a host's script what no page can hear

**Date**: 2026-12-23
**Lesson**: An event that is over before a script can add a listener is silent to every probe that is a page, and the probe then says that the browsers do as the standard does. A script that the browser itself puts into each new document (CDP `Page.addScriptToEvaluateOnNewDocument`) runs before all of it and hears it.

**Why**: A frame inserted with no src has its initial about:blank and its load event before `append()` returns. A page gets at the frame's window no sooner than in the iframe's own load listener, so a listener on the window hears nothing. WPT's initial-empty-document/load-pageshow-events-iframe-contentWindow.html says "load & pageshow events do not fire", all browsers pass it, and what it shows is that they do not fire LATER. The standard fires neither, so the test, the standard and Crane agreed. Agents do hear it: their init scripts are in the document first, and one that starts on DOMContentLoaded or load started in Chrome and never in Crane.

**What Happened**: GitHub #154 asked why `performance.timing.loadEventStart` was set in the three browsers and not in Crane. The times were the only trace a page could see. A new-document script with one line a listener told the rest in one run (tmp/probes/parse2-154/cdp154.py): in Chrome it runs, hears DOMContentLoaded, load, then the element's load, then pageshow; in Crane it heard pageshow alone. The same script with a `const` at its top showed two more bugs in its next run: Crane ran it twice in one Window (GitHub #887), and lent the Window of an about:blank that the frame had stayed at to the page after it, which no browser does (GitHub #889).

**Fix**:
1. For a question about what a new document goes through, write the probe as a new-document script too, and run it against Chrome and Crane with the same small CDP client: the events with their target, `document.readyState` and the times set so far.
2. Give the script a top-level `const` and let it push to a list on its global: a second run throws, and the list says in which document it ran. A mark on the window says whether the next document has the same one.
3. Ask Firefox and Safari what is left for a page to see (the times, the mark), and look for a fourth case: a frame that stays, one on its way, one that script touched on the way, one sent on after it had stayed.

**Takeaway**: **"No page hears it" is not "it does not happen": before you follow the standard against a time or a flag that the browsers set, listen from where a host's script listens.**
