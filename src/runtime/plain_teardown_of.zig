//! `VTable.plain_teardown` at comptime (lane parse2, GitHub #680): how a node type whose teardown
//! has nothing to do but give back what every node of it holds is freed without running its
//! destruction chain. NOT BUILT YET: no type is plain, every node goes through its chain.

/// What a composed teardown is told of the State it is for, beside its levels' declarations.
pub const Shape = struct {
    /// The State block.
    size: usize,
    alignment: usize,
    /// Per level, in the order the declarations are given (base first): whether the level's state
    /// is kept in the State block, so that the chain has a live bit for it (runtime.OwnState).
    kept: []const bool,
    /// Where in the State block the generated levels keep the objects their [SameObject]
    /// attributes answer (`own.cached_*`, `?*Instance`), once something read them: the chain ends
    /// each one's edge (dom.same_object_cache.end).
    objects: []const usize,
};

/// The VTable's `plain_teardown` for an interface whose generated State is `State`.
pub fn plainTeardownOf(comptime State: type) ?*const anyopaque {
    _ = State;
    return null;
}

/// The InternalState types of `State`'s chain, most derived first, when every level declares
/// `plain_teardown`; null when one does not.
pub fn declaringLevels(comptime State: type) ?[]const type {
    _ = State;
    return null;
}
