//! An ElementInternals and the FormData that is its element's submission value die in one collection, and each has a finalizer of its own. The
//! internals' end let go of the FormData as if nothing had ever wrapped it, while the FormData's finalizer had not run: a build with checks
//! ended there, now and then, in custom-elements/form-associated/ElementInternals-setFormValue.html. Which of the two runs first is the
//! collector's: here are enough of them for both orders.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn internalsWithFormData() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.made = 0;
        \\customElements.define('x-field', class extends HTMLElement {
        \\  static formAssociated = true;
        \\  constructor() { super(); this.internals = this.attachInternals(); }
        \\});
        \\globalThis.fill = (count, set) => {
        \\  for (let i = 0; i < count; i++) {
        \\    const field = document.createElement('x-field');
        \\    const data = new FormData();
        \\    data.append('name', 'value ' + i);
        \\    data.append('file', new File(['text'], 'name.txt'));
        \\    set(field.internals, data);
        \\    made++;
        \\  }
        \\};
    );
    const values = [_][]const u8{
        "fill(200, (internals, data) => internals.setFormValue(data));",
        // The state apart from the value, and each of them twice: the first is let go while the internals stand.
        "fill(200, (internals, data) => internals.setFormValue('value', data));",
        "fill(200, (internals, data) => { internals.setFormValue(data, data); internals.setFormValue(new FormData(), data); });",
        "fill(200, (internals, data) => { internals.setFormValue(data); internals.setFormValue(null); });",
    };
    for (values) |source| {
        try page.run(source);
        // What the collection found dead ends at the safe points after it.
        for (0..3) |_| {
            try page.run("TestUtils.gc();");
            try page.settle();
        }
    }
    const got = try page.evaluate("String(made)");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("800", got);
}

test "an ElementInternals and the FormData that is its value end in either order" {
    try helpers.onFreshThread(internalsWithFormData);
}
