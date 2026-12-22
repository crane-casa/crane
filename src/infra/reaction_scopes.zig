//! The count of a window agent's open [CEReactions] scopes (HTML 4.13.6).
//!
//! Every [CEReactions] member pushes an element queue on its agent's custom element reactions stack before its steps
//! and pops it after them, and in nearly every call nothing was put in it. So a push is one count, and a pop is another
//! unless a reaction waits: the stack makes a queue when the first reaction is enqueued in a scope
//! (html/custom_elements/reactions.zig). The two sides are in modules that do not see each other - the bracket in the
//! runtime (ce_reactions.zig), the stack in html_core - so what they share is here.
//!
//! Blink's CEReactionsScope is the same: a pointer to the scope below it, and a stack only once `Enqueue...` is called
//! (core/html/custom/ce_reactions_scope.h).

/// One custom element reactions stack's scopes. Its owner is the stack; a realm points at it
/// (runtime.ContextData.reaction_scopes) while its Window holds the window agent it is of.
pub const ReactionScopes = struct {
    /// The scopes open now.
    depth: usize = 0,
    /// An element has a reaction record, so a scope that ends may have a queue to invoke or records to let go: the
    /// stack's own `end` runs, not only the count. False whenever the stack holds no queue and no record.
    has_records: bool = false,
};
