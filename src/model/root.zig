//! Window, tab, split and pane state for a single daemon.

const identifiers = @import("id.zig");
const tree = @import("state.zig");

pub const module_name = "model";

pub const closing = @import("closing.zig");
pub const limits = @import("limits.zig");
pub const geometry = @import("geometry.zig");
pub const Id = identifiers.Id;
pub const shortPrefixLen = identifiers.shortPrefixLen;
pub const matchPrefix = identifiers.matchPrefix;

pub const State = tree.State;
pub const Action = tree.Action;
pub const Event = tree.Event;
pub const Error = tree.Error;
pub const Window = tree.Window;
pub const Tab = tree.Tab;
pub const Node = tree.Node;
pub const Split = tree.Split;
pub const Pane = tree.Pane;
pub const PaneKind = tree.PaneKind;
pub const NewPane = tree.NewPane;
pub const Axis = tree.Axis;
pub const Direction = tree.Direction;
pub const countPanes = tree.countPanes;
pub const depth = tree.depth;
pub const firstPane = tree.firstPane;
pub const lastPane = tree.lastPane;

test {
    _ = identifiers;
    _ = tree;
    _ = @import("state-test.zig");
    _ = @import("geometry-test.zig");
    _ = @import("property-test.zig");
}
