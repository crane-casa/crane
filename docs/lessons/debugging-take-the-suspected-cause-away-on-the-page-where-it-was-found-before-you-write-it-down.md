# Debugging: Take the suspected cause away on the page where it was found, before you write it down

**Date**: 2026-12-26
**Lesson**: A script that runs before the page's own can give the page the answer that the browsers give. When the difference goes with it, the cause is found and its worth is measured; when it stays, the cause is another.

**Why**: A real page that Crane shows otherwise than the browsers has hundreds of differences and a few causes. A wrong answer that is found near a wrong picture is not its cause, and one that explains fifty of them does not look like it. The rule is an old one here (debugging-a-cause-named-from-a-mechanism-is-a-hypothesis-until-the-measurement-that-showed-the-symptom-is-repeated.md); on a page it costs no build.

**What Happened**: 43 recorded pages were opened in Crane, Chrome, Firefox and Safari, and what the three browsers agree on was compared. Both mistakes were made with the same list.

- Nine arrows of booking.com's carousels could be seen in Crane alone. `isIntersecting` was wrong for observers with a threshold (GitHub #1648), carousels hide their arrows with such observers, and the issue said that these nine came from it. They did not: the page's code compares the ratio itself. A wrapper around `IntersectionObserver` that answered as the browsers do left all nine. The scroll containers stood at 8 and not at 0, because Crane does not snap (#1656).
- Amazon's page had 67 links and 194 elements too many, ESPN's score board no arrows, a video player letters 1.4 times as large. They were noted one by one, "popups that stand", "chance", "the width of the player". A look at the classes of `<html>` said `touch`: `ontouchstart` was in `window`. Four `delete` statements before the first script, and 66 of 70 links and 196 of 203 elements on thirty pages were as in the browsers (#145).

**Fix**:
1. Write the browsers' answer as a script and give it to the page before its own: `Page.addScriptToEvaluateOnNewDocument`, the replayed recording, the same comparison. That is five minutes, and it needs no build.
2. Say in the issue which differences went, by number, on which pages. What was not tried is written down as not tried.
3. Ask `document.documentElement.className` and `matchMedia()` of a page that is laid out otherwise, before any box is measured: a page tells there what it takes the browser for.
4. Ask the same question of all pages, not of the one: a grep through the recorded scripts for the name (`ontouchstart`: 30 of 43) says how far a cause goes.

**Takeaway**: **Before a cause goes into an issue, take it away on the page where the difference was seen: a script before the page's own costs five minutes and says whether it is the cause, and what it is worth.**
