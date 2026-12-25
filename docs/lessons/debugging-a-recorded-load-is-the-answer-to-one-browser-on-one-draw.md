# Debugging: A recorded load is the answer to one browser on one draw

**Date**: 2026-12-25
**Lesson**: Before a difference between two browsers on a recorded site is taken for a fault of either, take away what the record itself decides: whether the page took the recording browser for a robot, what it drew by lot, and which of several answers the server gives to an address that is not quite the recorded one.

**Why**: A site answers a visitor, not an address. It asks who is there (`navigator.webdriver`), draws lots (`Math.random()` for an experiment), and puts a number of its own into most of its later addresses. A record has the answers to what one browser asked in one load; another browser, or the same one a second time, asks for other files, and gets 404 or somebody else's answer. The page then goes on from there, and the two trees differ by hundreds of elements for a reason that is in neither engine.

**What Happened**: GH #460, four news sites recorded once each in Chrome 160 and served to Chrome and Crane by SOCKS5. Three differences looked like Crane's:
1. politico.com: 204 requests for Chrome's 844, 68 scripts for 230. The site's advertisement library puts half of its visitors into an experiment (`Math.random() * 100 >= 50`); the recorded load was in it, Crane's was not, and the file that the others get (`hashMap.json`) was not in the record. With the one file as an answer to both names: 822 and 846 requests, 2,468 and 2,469 elements.
2. apnews.com: 110 requests to a server that Chrome never asked. A script that looks for ad blockers fetches two well-known addresses, which the record had not, and takes the 404 for a blocker. It had not looked in Chrome: Chrome over `--remote-debugging-pipe` says `navigator.webdriver === true`, and the script leaves robots alone. With `--disable-blink-features=AutomationControlled` both browsers do the same.
3. apnews.com: 15 frames loaded twice. The replay gave any address with another query the first recorded answer of its path, which was another frame's list.
What was left after these three was one real thing: a navigation bar that needs a flex layout (GH #512).

**Fix**:
1. Record, and compare, with `--disable-blink-features=AutomationControlled` and a user agent without "Headless".
2. Serve the same record to the recording browser first. Where it does not get its own tree back, the record has a gap, not the other browser.
3. Compare the addresses before the trees, and look at the first one that only one browser asks for: the script that asks says why. A draw gets the other name as an alias; two well-known addresses get a made-up answer.
4. An address with another query is answered by the recorded one that has the most parameters in common, never by the first of its path.
5. Read what each page throws and which `error` events it gets, in both: 30 "ResizeObserver loop" errors in one and none in the other pointed at the bar.

**Takeaway**: **A replay is right when the browser that made the record gets its own page back; only then is a difference the other browser's.**
