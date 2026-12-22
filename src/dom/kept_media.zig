//! The media values a top-level traversable's documents read their style
//! with, kept with the stamp they were built at (GitHub #598 round 2). They
//! are the tab's - its viewport, its host's overrides, its screen, the
//! platform's preferences - so its browsing context holds them, beside its
//! reported screen (html.window.BrowsingContext.kept_media), and a Document's
//! state stays the size it was: held there they moved every Document, a
//! DOMParser's and a template's included, two arena classes up.
//!
//! Only the types: webidl Document's styleMediaValues builds the values and
//! says what moves the stamp.
const platform = @import("platform");
const MediaValues = @import("css").media_queries.MediaValues;

/// Media values, and the stamp they are valid for.
pub const KeptMedia = struct { stamp: MediaStamp, values: MediaValues };

/// What media values were built from: the Browser's layout inputs counter
/// (Navigables.layout_inputs), and the inputs no writer pushes to it -
/// whether the reading document's scripting is enabled, the platform's user
/// preferences and, while no screen was reported for the tab, the platform's
/// screen.
pub const MediaStamp = struct {
    layout_inputs: u64,
    scripting: bool,
    preferences: platform.UserPreferences = .{},
    screen: ?platform.ScreenInfo = null,

    /// Field by field: an extern struct's padding is no input.
    pub fn eql(a: MediaStamp, b: MediaStamp) bool {
        if (a.layout_inputs != b.layout_inputs or a.scripting != b.scripting) return false;
        if (!samePreferences(a.preferences, b.preferences)) return false;
        const s = a.screen orelse return b.screen == null;
        return sameScreen(s, b.screen orelse return false);
    }

    pub fn samePreferences(p: platform.UserPreferences, q: platform.UserPreferences) bool {
        return p.color_scheme == q.color_scheme and p.reduced_motion == q.reduced_motion and p.contrast == q.contrast and
            p.forced_colors == q.forced_colors and p.reduced_transparency == q.reduced_transparency;
    }

    pub fn sameScreen(s: platform.ScreenInfo, t: platform.ScreenInfo) bool {
        return s.width == t.width and s.height == t.height and s.avail_width == t.avail_width and s.avail_height == t.avail_height and
            s.color_depth == t.color_depth and s.pixel_depth == t.pixel_depth and s.device_pixel_ratio == t.device_pixel_ratio and
            s.orientation == t.orientation and s.orientation_angle == t.orientation_angle;
    }
};
