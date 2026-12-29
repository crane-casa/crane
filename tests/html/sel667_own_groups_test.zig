//! What the layout is told of a style that says nothing of the longhands that few styles say anything of: these are not looked at one by one (dom.layout_source `fill`, GitHub #717), and
//! what stands for them is what a style says that has groups of values of its own with nothing in them but the initial ones.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");

const layout_source = dom.layout_source;
const ComputedStyle = std.meta.Child(@FieldType(dom.style.engine.HeldStyle, "style"));
const LayoutStyle = platform.LayoutStyle;

test "a style that has groups of values of its own, and in them nothing but the initial ones, is laid out as one that has none" {
    const base = try ComputedStyle.initial(testing.allocator);
    defer base.release();
    const own = try base.clone(testing.allocator);
    defer own.release();
    inline for (layout_source.layout_longhands) |l| {
        const first = base.get(l);
        try own.set(l, .{ .keyword = if (first == .keyword and first.keyword == .auto) .none else .auto });
        try own.set(l, first);
    }
    // (One by one they were given it: each group with one of them is the style's own.)
    try testing.expect(base.held.mask == 0 and @popCount(own.held.mask) > 10);
    var steps: std.ArrayList(platform.LayoutStep) = .empty;
    defer steps.deinit(testing.allocator);
    const calculations: layout_source.Calculations = .{ .steps = &steps, .allocator = testing.allocator, .grids = testing.allocator };
    var plain: LayoutStyle = .{};
    try layout_source.fill(base, calculations, &plain);
    var asked: LayoutStyle = .{};
    try layout_source.fill(own, calculations, &asked);
    inline for (@typeInfo(LayoutStyle).@"struct".field_names) |field| {
        const a = @field(plain, field);
        const b = @field(asked, field);
        // (A width of columns that nobody gave is no number.)
        if (@TypeOf(a) == f64 and std.math.isNan(a)) try testing.expect(std.math.isNan(b)) else testing.expectEqual(a, b) catch |err| {
            std.debug.print("LayoutStyle.{s}\n", .{field});
            return err;
        };
    }
    try testing.expectEqual(layout_source.Effects.of(base, false), layout_source.Effects.of(own, false));
    try testing.expect(!layout_source.layoutValuesDiffer(base, own));
}
