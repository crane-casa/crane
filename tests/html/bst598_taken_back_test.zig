//! A page that takes a navigation of its own back from an event in which it hears of it (GitHub #1896): from the popstate of a link to a part of the page, or from
//! currententrychange. The entry has come by then, so going back leads to the one before it. Crane had put it into the list behind what the event's handlers ask for,
//! and went one entry too far: to the page before. navigation.back() led nowhere, and nor did any after it.
//!
//! The rows are those of Chrome 160.0.8195.19, Firefox 162.0 and Safari 27.3, which differ in one alone (`answers`).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const page_url = "https://taken-back.test/page.html";

/// `takeBacks`: the event, how the page navigates, and what it does in the event. A row: where the page is in the event, its fragment and how many entries that is from
/// where it was before, and where it is at last; what became of the traversal's promise; and where the page is after going forward, back, and back once more.
const script =
    \\globalThis.off = null;
    \\globalThis.takeBack = async (event, way, back) => {
    \\  const quiet = r => { r.finished.catch(() => {}); r.committed.then(() => { said = 'committed'; }, e => { said = 'rejected'; }); }, turns = async () => { for (let i = 0; i < 12; i++) await new Promise(done => setTimeout(done)); }; let said = '-';
    \\  const ways = { fragment: u => { location.hash = u; }, link: u => { const a = document.body.appendChild(document.createElement('a')); a.href = '#' + u; a.click(); a.remove(); }, state: u => history.pushState(1, '', '#' + u), navigate: u => { const r = navigation.navigate('#' + u); r.committed.catch(() => {}); r.finished.catch(() => {}); } };
    \\  const backs = { 'history.back()': () => history.back(), 'navigation.back()': () => quiet(navigation.back()), 'traverseTo()': () => quiet(navigation.traverseTo(before.key)), 'history.go(-2)': () => history.go(-2), 'back, then on': () => { history.back(); location.hash = 'q'; } };
    \\  for (const u of ['1', '2', '3']) { location.hash = u; await turns(); } const before = navigation.currentEntry, base = navigation.entries().length - 1; let there = '';
    \\  const at = () => (location.hash || 'no fragment') + (navigation.currentEntry.url === location.href ? '' : ' with another entry') + ' ' + (navigation.currentEntry.index - base);
    \\  const target = event === 'currententrychange' ? navigation : window, hear = () => { target.removeEventListener(event, hear); there = at(); backs[back](); }; target.addEventListener(event, hear); ways[way]('p'); await turns();
    \\  const l = [there + ' to ' + at() + ' ' + said]; history.forward(); await turns(); l.push('forward ' + at()); history.back(); await turns(); l.push('back ' + at()); said = 'stands'; if (navigation.canGoBack) { quiet(navigation.back()); await turns(); l.push('navigation.back() ' + said + ' ' + at()); }
    \\  return l.join(', '); };
    \\globalThis.takeBacks = [['popstate', 'fragment', 'history.back()'], ['popstate', 'link', 'history.back()'], ['popstate', 'fragment', 'navigation.back()'], ['popstate', 'navigate', 'traverseTo()'], ['popstate', 'fragment', 'history.go(-2)'], ['popstate', 'fragment', 'back, then on'], ['currententrychange', 'fragment', 'history.back()'], ['currententrychange', 'state', 'history.back()'], ['currententrychange', 'fragment', 'navigation.back()'], ['currententrychange', 'state', 'navigation.back()'], ['currententrychange', 'navigate', 'navigation.back()'], ['currententrychange', 'state', 'traverseTo()'], ['currententrychange', 'state', 'back, then on'], ['hashchange', 'fragment', 'history.back()']];
    \\(async () => { const l = []; for (const t of takeBacks) l.push(t.join(' | ') + ': ' + await takeBack(...t)); off = l.join('\n'); })().catch((x) => { off = 'threw ' + x + x.stack; });
;

/// "back, then on": history.back() and then one more navigation. The traversal goes from where the page was when it asked, so in Chrome and in Safari; in Firefox from the
/// entry that has come since (`#p 1 to #p 1 -, forward #q 2, back #p 1, navigation.back() committed #3 0`).
const answers =
    \\popstate | fragment | history.back(): #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\popstate | link | history.back(): #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\popstate | fragment | navigation.back(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\popstate | navigate | traverseTo(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\popstate | fragment | history.go(-2): #p 1 to #2 -1 -, forward #3 0, back #2 -1, navigation.back() committed #1 -2
    \\popstate | fragment | back, then on: #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | fragment | history.back(): #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | state | history.back(): #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | fragment | navigation.back(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | state | navigation.back(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | navigate | navigation.back(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | state | traverseTo(): #p 1 to #3 0 committed, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\currententrychange | state | back, then on: #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
    \\hashchange | fragment | history.back(): #p 1 to #3 0 -, forward #p 1, back #3 0, navigation.back() committed #2 -1
;

test "a page that goes back from an event of its own navigation is where it was before it" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><link rel=icon href=\"data:,\"><body>", .{ .base_url = page_url });
    try page.runScript(script);
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluateScriptToString("String(off)", testing.allocator);
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, said, "null")) return testing.expectEqualStrings(answers, said);
        try give.check("the page's rows");
        _ = try browser.runEventLoopBlocking(5);
    }
}
