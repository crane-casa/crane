//! HTML Image Button state: the submitter's selected coordinate.
const runtime = @import("runtime");
const dom = @import("dom");

/// The image submitter's selected coordinate in CSS pixels.
pub const Coordinate = struct { x: i32, y: i32 };

/// What form entries and method=dialog read: the point that the click which
/// activated the button last was at, from the button's padding edge, or (0, 0)
/// (HTMLInputElement's activation behavior selects it).
pub fn selected(submitter: *runtime.Instance) Coordinate {
    const x, const y = dom.form_controls.selectedCoordinate(submitter);
    return .{ .x = x, .y = y };
}
