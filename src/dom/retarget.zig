//! DOM "retarget A against B" (DOM 4.8), for event dispatch's path and for
//! the IDL getters that report an object across shadow boundaries (an
//! event's `source`).
//!
//! It works on the nodes' NodeBase links: a root is the end of the
//! parent_node chain, a shadow root is a DocumentFragment whose instance is
//! a ShadowRoot, and its host is the ShadowRoot's host. Nothing walks
//! through the IDL getters (getRootNode, contains), which take the instance
//! bridge's lock at every step.
//!
//! Spec: https://dom.spec.whatwg.org/#retarget
const runtime = @import("runtime");
const interfaces = @import("interfaces");

const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");

/// `instance`'s node, or null when it is not a node.
pub fn nodeOf(instance: *runtime.Instance) ?*NodeBase {
    return instance_bridge.getNodeBase(instance);
}

/// `node`'s instance; null once the node's teardown released it (a listener
/// can tear down a node of the path it is dispatched along).
pub fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

/// DOM: a node's root - the topmost inclusive ancestor.
pub fn rootOf(node: *NodeBase) *NodeBase {
    var current = node;
    while (current.parent_node) |parent| current = parent;
    return current;
}

/// Whether `node` is a shadow root.
pub fn isShadowRoot(node: *NodeBase) bool {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return false;
    const instance = instanceOf(node) orelse return false;
    return instance.vtable == &interfaces.ShadowRoot.vtable;
}

/// `shadow`'s host, as a node - `shadow` a shadow root. Null when the host
/// is gone (a host freed before its shadow root, dom.shadow_hosts).
pub fn hostOf(shadow: *NodeBase) ?*NodeBase {
    const instance = instanceOf(shadow) orelse return null;
    const host = interfaces.ShadowRoot.get_host(instance) catch return null;
    return nodeOf(host);
}

/// The element that `child`, a node, is a child of, or the host of the shadow root that it is one of (Blink's ParentOrShadowHostElement).
pub fn parentElementOrHost(child: *runtime.Instance) ?*runtime.Instance {
    const parent = (nodeOf(child) orelse return null).parent_node orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return instanceOf(parent);
    return instanceOf(hostAbove(parent) orelse return null);
}

/// Whether `shadow`, a shadow root, is closed.
pub fn isClosed(shadow: *NodeBase) bool {
    const instance = instanceOf(shadow) orelse return false;
    const mode = interfaces.ShadowRoot.get_mode(instance) catch return false;
    return mode == ._closed_;
}

/// The host `root` is the shadow root of; null for a root that is none, and
/// for one whose host is gone.
fn hostAbove(root: *NodeBase) ?*NodeBase {
    return if (isShadowRoot(root)) hostOf(root) else null;
}

/// DOM: a node's shadow-including root - its root, or its root's host's
/// shadow-including root when that is a shadow root.
pub fn shadowIncludingRootOf(node: *NodeBase) *NodeBase {
    var root = rootOf(node);
    while (hostAbove(root)) |host| root = rootOf(host);
    return root;
}

/// How many trees `root`'s tree is in: 0 for a document's.
fn treesAround(root: *NodeBase) usize {
    var trees: usize = 0;
    var at = root;
    while (hostAbove(at)) |host| : (trees += 1) at = rootOf(host);
    return trees;
}

/// DOM "retarget A against B" on nodes: `a` a node, `b` a node or null for an
/// object that is not one. "Repeat: if one of the following is true - A's root
/// is not a shadow root; B is a node and A's root is a shadow-including
/// inclusive ancestor of B - then return A; set A to A's root's host."
///
/// A tree is a shadow-including ancestor of B when it is one of the trees B is
/// in, and that one is in as many trees as it is itself. So the answer is
/// found by going up from both, the deeper one first, to the first tree they
/// share: each tree is climbed twice at most. Asking for each of A's trees
/// whether B is in it climbed B's every time, the square of how many shadow
/// trees a page puts in one another, for each step of an event's path.
pub fn retargetNode(a_given: *NodeBase, b: ?*NodeBase) *NodeBase {
    var a = a_given;
    var a_root = rootOf(a);
    // Nearly every node's.
    if (!isShadowRoot(a_root)) return a;
    const target = b orelse {
        while (hostAbove(a_root)) |host| {
            a = host;
            a_root = rootOf(a);
        }
        return a;
    };
    var b_root = rootOf(target);
    if (a_root == b_root) return a;
    var a_trees = treesAround(a_root);
    var b_trees = treesAround(b_root);
    while (b_trees > a_trees) : (b_trees -= 1) b_root = rootOf(hostAbove(b_root).?);
    // A tree in none is the end of the way up, and is asked nothing: its root
    // is not looked for.
    while (a_trees > 0) : (a_trees -= 1) {
        if (a_trees == b_trees) {
            if (a_root == b_root) break;
            const host = hostAbove(b_root).?;
            if (b_trees > 1) b_root = rootOf(host);
            b_trees -= 1;
        }
        a = hostAbove(a_root).?;
        if (a_trees > 1) a_root = rootOf(a);
    }
    return a;
}

/// DOM "retarget A against B" on any objects, as event dispatch asks it:
/// null (no relatedTarget) retargets to null, and an A that is not a node
/// to itself (step 1's first case).
pub fn retargetAgainst(a: ?*runtime.Instance, b: *runtime.Instance) ?*runtime.Instance {
    const a_instance = a orelse return null;
    const a_node = nodeOf(a_instance) orelse return a_instance;
    const result = retargetNode(a_node, nodeOf(b));
    if (result == a_node) return a_instance;
    return instanceOf(result) orelse a_instance;
}

/// DOM "retarget A against B" for the IDL getters: `a_given` is an Element
/// (an event's source), so always a node; `b` is the object it is reported
/// to, or null.
///
/// Spec: https://dom.spec.whatwg.org/#retarget
pub fn retarget(a_given: *runtime.Instance, b: ?*runtime.Instance) !*runtime.Instance {
    const a_node = nodeOf(a_given) orelse return a_given;
    const b_node: ?*NodeBase = if (b) |target| nodeOf(target) else null;
    const result = retargetNode(a_node, b_node);
    if (result == a_node) return a_given;
    return instanceOf(result) orelse a_given;
}
