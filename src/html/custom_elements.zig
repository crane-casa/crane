//! HTML custom element reactions; mutable queues belong to one AgentHost.
const ce = @import("dom").custom_elements;
const driver = @import("custom_elements/driver.zig");

pub const CustomElementDefinition = ce.Definition;
pub const Reaction = ce.Reaction;
pub const CallbackType = ce.CallbackType;
pub const AgentState = ce.AgentState;
pub const begin = driver.begin;
pub const end = driver.end;
pub const settle = driver.settle;
pub const clearRealm = driver.clearRealm;
pub const clearElement = driver.clearElement;
pub const cancelElement = driver.cancelElement;
pub const stateForRealm = driver.stateForRealm;
pub const enqueueCallback = driver.enqueueCallback;
pub const enqueueUpgrade = driver.enqueueUpgrade;
pub const callbackFromMutation = driver.callbackFromMutation;
pub const reportThrown = driver.reportThrown;
pub const pushConstructor = driver.pushConstructor;
pub const activeRegistry = driver.activeRegistry;
pub const hasDefinitions = driver.hasDefinitions;
pub const parseFragment = @import("custom_elements/fragment.zig").parse;
pub const parseFragmentUnsafe = @import("custom_elements/fragment.zig").parseUnsafe;
pub const parseFragmentUnsafeIn = @import("custom_elements/fragment.zig").parseUnsafeIn;
pub const parseFragmentToFilter = @import("custom_elements/fragment.zig").parseToFilter;
pub const States = @import("custom_elements/states.zig").States;

/// Form owner and disabled-state resets for form-associated custom elements,
/// only where a mutation can change them (CE2-S1).
pub const form_owner = @import("custom_elements/form_owner.zig");
