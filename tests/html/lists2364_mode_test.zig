//! A document that is written again in another mode (GitHub #2364): `document.open()` sets no-quirks mode, and the parser quirks mode where what is
//! written has no doctype. Classes are compared without regard to case in quirks mode alone (Selectors 4 6.6), so what the document's searches
//! keep of its classes goes with the mode.
const helpers = @import("edges_node_holders_helpers.zig");

/// The mode of the document: classes and ids without regard to case in quirks mode.
fn modeOfTheDocument() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.must = (what, right) => { if (!right) throw new Error(what); };");
    try page.run(
        \\const frame = document.createElement('iframe'); document.body.append(frame);
        \\const write = (start) => { const d = frame.contentDocument; d.open(); d.write(start + '<body>' + '<s class=Q></s>'.repeat(90)); d.close(); return d; };
        \\for (let round = 0; round < 2; round++) {
        \\  let d = write('<!doctype html>'); for (let i = 0; i < 3; i++) { must('case is regarded', d.querySelectorAll('s.q').length === 0); must('of every element', d.querySelector('.q') === null); }
        \\  d = write(''); for (let i = 0; i < 3; i++) { must('case is not regarded', d.querySelectorAll('s.q').length === 90); must('nor of the first', d.querySelector('.q') === d.querySelector('s')); }
        \\}
    );
}

test "a document that is written again in another mode answers by that" {
    try helpers.onFreshThread(modeOfTheDocument);
}
