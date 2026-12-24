//! A legend's `form` is its fieldset's, when a fieldset is its parent, and null otherwise (HTML 4.10.16): it was null always (GitHub #223).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn legends() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<form id=f><fieldset id=in><legend></legend><div><legend></legend></div></fieldset><legend></legend></form>' +
        \\    '<form id=g></form><fieldset id=out form=g><legend></legend><legend></legend></fieldset><fieldset id=alone><legend></legend></fieldset><legend></legend>';
        \\  const forms = () => [...document.querySelectorAll('legend')].map(l => l.form && l.form.id).join();
        \\  const first = forms(), legend = document.querySelector('legend'), fieldset = document.getElementById('in');
        \\  fieldset.setAttribute('form', 'g'); const named = legend.form && legend.form.id;
        \\  fieldset.remove(); const taken = legend.form;
        \\  document.getElementById('out').append(legend); const moved = legend.form && legend.form.id;
        \\  return [first, named, taken, moved, document.createElement('legend').form].map(String).join(' ');
        \\})()
    );
    defer testing.allocator.free(said);
    // Of the seven: in the fieldset, in a div of it, in the form alone, two of the fieldset that names its form, of one with none, in the body.
    try testing.expectEqualStrings("f,,,g,g,, g null g null", said);
}

test "a legend's form is its fieldset's (GitHub #223)" {
    try helpers.onFreshThread(legends);
}
