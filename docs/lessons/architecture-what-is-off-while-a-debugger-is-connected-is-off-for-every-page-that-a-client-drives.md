# Architecture: What is off while a debugger is connected is off for every page that a client drives

**Date**: 2026-12-24
**Lesson**: "Somebody is connected over the DevTools protocol" says nothing about what they ask. An optimization that the inspector cannot live with is taken back where the inspector asks the question, for the document that it asks about, and not switched off by the connection.

**Why**: A person with the DevTools open is the rare case here. Puppeteer, Playwright, the MCP server and `crane serve` are clients of the same protocol, and they are how most pages of a headless browser are loaded. A gate that reads "a client is there" (`inspector_probes.titlesObserved()`, `active()`) puts all of them on the slow way, for a question - which sheet is this rule in - that none of them asks.

**What Happened**: The style sheets of one text share their rules and the index of them (GitHub #1129, src/dom/style/text_sheets.zig). DevTools names a matched rule by its sheet, and a shared rule has none, so the first version shared nothing while a client was connected. All its tests were green and all counts good: tests and counts run without a client. Reading the gate's own text again - "how many Browsers the CDP remote end has adopted" - showed that every page an agent drives would have had each component's style element read, indexed and kept for itself, as before.

**Fix**:
- The two functions that DevTools' CSS domain reads sheets and rules by give each sheet of that document its own rules first (`StyleEngine.sheetsStandAlone`, from `activeStyleSheets` and `inspectMatchedRules`). One that was looked at shares with none that comes later.
- What the client is told must not change by it: the sheet's version moves, so `isMutable`, which was read off the version, reads a flag that only a change sets (`SheetRecord.written`).
- A test drives a page through the protocol and holds both halves: shared until CSS.enable, and then each its own id, text, ranges and edits (tests/devtools/bind621_same_text_test.zig).

**Takeaway**: **Before you write "not while DevTools is there", ask which command needs it, and give the answer there. Then test the fast way with a client connected: for a headless browser that is the usual page.**
