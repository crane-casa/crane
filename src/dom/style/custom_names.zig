//! The custom-property names a computed style lists, kept from one read to
//! the next (GitHub #424, #598).
//!
//! CSSOM 7.2 (getComputedStyle step 5): the declarations of a computed style
//! are every supported longhand, then every custom property with a value.
//! `length` and `item(i)` both need the list of the second part, so an
//! enumeration that built it on every call was O(n^2) in the custom
//! properties (973 names, 529 custom, on each nytimes.com element). Blink
//! keeps the list on the style, built once (core/style/computed_style.cc
//! ComputedStyle::GetVariableNames, cached_data_->variable_names_).
//!
//! Here the document's style engine keeps one, the last style's that was
//! asked (engine.customNames). It was the declaration object's own until the
//! object lost its native half: `getComputedStyle(e).item(i)`, a new object
//! each time, built it again on every call, and every kept declaration held
//! a set of references. An enumeration reads one element at a time.
//!
//! The list is a function of three objects of the style: its inherited and
//! its own custom-property records and its registrations snapshot. It is kept
//! with a REFERENCE on each (all are counted, and never changed after they
//! are made), so a later style uses the list only when it holds those very
//! objects - an address compare that is exact because nothing can free and
//! reuse an object this holds (lesson architecture-a-cache-keyed-by-address-
//! must-exclude-objects-their-owner-rewrites-in-place) - and the names,
//! borrowed from them, stay valid.

const std = @import("std");
const css = @import("css");
const ComputedStyle = css.computed_style.ComputedStyle;
const CustomProperties = css.custom_properties.CustomProperties;
const Snapshot = css.registered_properties.Snapshot;

pub const Kept = struct {
    custom: ?*CustomProperties = null,
    custom_own: ?*CustomProperties = null,
    registered: ?*Snapshot = null,
    /// OWNED: `allocator`'s, code-point order. The names are the records'.
    names: []const []const u8 = &.{},

    /// `style`'s names: the list kept, when `style` is made of the objects it
    /// was built from, else a new one, kept in place of the one before.
    /// Without memory for it nothing changes.
    pub fn of(self: *Kept, allocator: std.mem.Allocator, style: *const ComputedStyle) error{OutOfMemory}![]const []const u8 {
        if (self.custom == style.custom and self.custom_own == style.custom_own and self.registered == style.registered) return self.names;
        const names = try style.customNames(allocator);
        // The new references first: the styles may share a record.
        if (style.custom) |record| record.retain();
        if (style.custom_own) |record| record.retain();
        if (style.registered) |snapshot| snapshot.retain();
        self.clear(allocator);
        self.* = .{ .custom = style.custom, .custom_own = style.custom_own, .registered = style.registered, .names = names };
        return names;
    }

    pub fn clear(self: *Kept, allocator: std.mem.Allocator) void {
        allocator.free(self.names);
        if (self.custom) |record| record.release();
        if (self.custom_own) |record| record.release();
        if (self.registered) |snapshot| snapshot.release();
        self.* = .{};
    }
};
