const std = @import("std");
const testing = std.testing;

const Theme = @import("Theme.zig");
const icons = @import("icons.zig");
const motion = @import("motion.zig");
const text = @import("text.zig");
const Tree = @import("Tree.zig");
const Id = Tree.Id;
const alert_dialog = @import("alert_dialog.zig");
const dialog = @import("dialog.zig");
const State = alert_dialog.State;
const update = alert_dialog.update;
const Outcome = alert_dialog.Outcome;

const byte_width = 7;

fn fixedWidth(_: *anyopaque, bytes: []const u8, _: text.Style, _: text.Figures) f32 {
    return @floatFromInt(bytes.len * byte_width);
}

/// `fixedWidth` keeps no state.
var no_state: u8 = 0;
const measurer: text.Measurer = .{ .context = &no_state, .widthFn = fixedWidth };

/// The actions of `sample`, by index.
const stay = 0;
const close = 1;

const sample_actions = [_]alert_dialog.Action{
    .{ .label = "Stay", .role = .dismiss, .key_cap = "Esc" },
    .{ .label = "Close", .variant = .destructive },
};

/// A quit prompt: an outline button that dismisses, then a destructive
/// one, which has the focus.
fn sample() alert_dialog.Request {
    return .{ .title = "Close?", .body = "Running", .actions = &sample_actions, .focus = close };
}

const Fixture = struct {
    nodes: [alert_dialog.node_max]Tree.Node = undefined,
    lines: [8]text.Line = undefined,

    fn tree(self: *Fixture) Tree {
        return .init(&self.nodes, &self.lines);
    }
};

fn nodeById(tree: *const Tree, id: Id) ?*const Tree.Node {
    for (tree.items()) |*node| {
        if (node.box.id == id) return node;
    }
    return null;
}

/// The face of the button of action `index`: the only child of the ring
/// slot that carries the id.
fn face(tree: *const Tree, index: u8) *const Tree.Node {
    for (tree.items(), 0..) |node, at| {
        if (node.box.id == alert_dialog.actionId(index)) return &tree.nodes[at + 1];
    }
    unreachable;
}

fn textByBytes(tree: *const Tree, bytes: []const u8) ?*const Tree.Node {
    for (tree.items()) |*node| {
        switch (node.content) {
            .text => |t| if (std.mem.eql(u8, t.bytes, bytes)) return node,
            else => {},
        }
    }
    return null;
}

test "dialog: enters, sits, leaves, and is gone" {
    var state: State = .empty;
    try testing.expectEqual(null, state.phase.wakeMs());

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .open = sample() }));
    try testing.expectEqual(dialog.Phase{ .entering = 0 }, state.phase);
    try testing.expectEqual(motion.frame_ms, state.phase.wakeMs());
    // A second open while it is up does nothing.
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .open = sample() }));

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .tick = 100 }));
    try testing.expectEqual(dialog.Phase{ .entering = 100 }, state.phase);
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .tick = 100 }));
    try testing.expectEqual(dialog.Phase.open, state.phase);
    try testing.expectEqual(null, state.phase.wakeMs());
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .tick = 1000 }));

    try testing.expectEqual(Outcome.redraw, update(&state, .dismiss));
    try testing.expectEqual(dialog.Phase{ .leaving = 0 }, state.phase);
    // Nothing is taken while it is leaving.
    try testing.expectEqual(Outcome.quiet, update(&state, .dismiss));
    try testing.expectEqual(Outcome.quiet, update(&state, .activate));
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .take = close }));

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .tick = 199 }));
    try testing.expectEqual(Outcome.closed, update(&state, .{ .tick = 1 }));
    try testing.expectEqual(dialog.Phase.closed, state.phase);
    try testing.expectEqual(null, state.phase.wakeMs());
}

test "dialog: opened again while leaving, it comes back from where it was" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });
    _ = update(&state, .{ .tick = Theme.duration });
    _ = update(&state, .dismiss);
    _ = update(&state, .{ .tick = 50 });
    try testing.expectEqual(dialog.Phase{ .leaving = 50 }, state.phase);

    var again = sample();
    again.title = "Again?";
    again.focus = stay;
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .open = again }));
    try testing.expectEqual(dialog.Phase{ .entering = 150 }, state.phase);
    try testing.expectEqualStrings("Again?", state.title());
    try testing.expectEqual(stay, state.focus);
    // The focused action dismisses, so it leaves from as far as it got.
    try testing.expectEqual(Outcome.redraw, update(&state, .activate));
    try testing.expectEqual(dialog.Phase{ .leaving = 50 }, state.phase);
}

test "dialog: with motion off it opens and closes at the next tick" {
    var state: State = .{ .motion = .none };
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .open = sample() }));
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .tick = 1 }));
    try testing.expectEqual(dialog.Phase.open, state.phase);

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    try testing.expectEqual(Outcome.redraw, update(&state, .dismiss));
    // Leaving with motion off, it is already invisible.
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try testing.expectEqual(0, tree.nodes[scrim].box.fill.a);
    try testing.expectEqual(Outcome.closed, update(&state, .{ .tick = 1 }));
}

test "dialog: choosing closes at once and says which, a dismiss button leaves" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .pointer = close }));
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .pointer = close }));
    try testing.expectEqual(close, state.hover);
    // Off both buttons, and an index no button has.
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .pointer = alert_dialog.no_action }));
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .pointer = 2 }));

    // Taking an action does not depend on the focus: a caller's shortcut,
    // such as the quit prompt's Y, sends this.
    _ = update(&state, .{ .focus = .next });
    try testing.expectEqual(stay, state.focus);
    try testing.expectEqual(Outcome{ .chosen = close }, update(&state, .{ .take = close }));
    try testing.expectEqual(dialog.Phase.closed, state.phase);

    _ = update(&state, .{ .open = sample() });
    try testing.expectEqual(Outcome{ .chosen = close }, update(&state, .activate));

    _ = update(&state, .{ .open = sample() });
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .take = stay }));
    try testing.expect(state.phase == .leaving);
    // An action the dialog does not have.
    _ = update(&state, .{ .tick = Theme.duration });
    _ = update(&state, .{ .open = sample() });
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .take = 2 }));
}

test "dialog: focus walks the row and wraps, and starts where asked" {
    const three = [_]alert_dialog.Action{
        .{ .label = "Discard", .variant = .destructive },
        .{ .label = "Cancel", .role = .dismiss },
        .{ .label = "Save", .variant = .primary },
    };
    var state: State = .empty;
    _ = update(&state, .{ .open = .{ .title = "Save changes?", .actions = &three } });
    try testing.expectEqual(alert_dialog.no_action, state.focus);
    // Nothing is taken until a button has the ring.
    try testing.expectEqual(Outcome.quiet, update(&state, .activate));

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .focus = .next }));
    try testing.expectEqual(0, state.focus);
    _ = update(&state, .{ .focus = .next });
    _ = update(&state, .{ .focus = .next });
    try testing.expectEqual(2, state.focus);
    _ = update(&state, .{ .focus = .next });
    try testing.expectEqual(0, state.focus);
    _ = update(&state, .{ .focus = .previous });
    try testing.expectEqual(2, state.focus);
    try testing.expectEqual(Outcome{ .chosen = 2 }, update(&state, .activate));

    // Backwards into the row lands on its last button.
    _ = update(&state, .{ .open = .{ .title = "Save changes?", .actions = &three } });
    _ = update(&state, .{ .focus = .previous });
    try testing.expectEqual(2, state.focus);

    // One button: the focus has nowhere to go.
    state = .empty;
    _ = update(&state, .{ .open = .{ .title = "Done", .actions = &.{.{ .label = "OK", .variant = .primary }}, .focus = 0 } });
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .focus = .next }));
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .focus = .previous }));
    try testing.expectEqual(Outcome{ .chosen = 0 }, update(&state, .activate));
}

test "dialog: a click off the buttons drops the ring" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });
    _ = update(&state, .{ .tick = Theme.duration });
    try testing.expectEqual(close, state.focus);

    try testing.expectEqual(Outcome.redraw, update(&state, .blur));
    try testing.expectEqual(alert_dialog.no_action, state.focus);
    try testing.expectEqual(dialog.Phase.open, state.phase);
    try testing.expectEqual(Outcome.quiet, update(&state, .blur));
    try testing.expectEqual(Outcome.quiet, update(&state, .activate));

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    _ = try alert_dialog.view(&state, &tree, &Theme.dark);
    const button = nodeById(&tree, alert_dialog.actionId(close)).?;
    try testing.expectEqual(0, tree.nodes[button.parent].box.border.a);
    try testing.expectEqual(0, button.box.border.a);
}

test "dialog: the card is centered, actions run left to right, the ring is on the focus" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });
    // Fully in, so the scrim's alpha is the token's 50%.
    _ = update(&state, .{ .tick = Theme.duration });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try tree.layout(measurer, 1000, 600);
    try testing.expectEqual(128, tree.nodes[scrim].box.fill.a);

    // Body box: 24 + (28 + 8 + 20) + 24 = 104, separator: 1, footer: 16 + 42 + 16 = 74 -> 179 high.
    // x = (1000 - 420) / 2, y = (600 - 179) / 2.
    const card = &tree.nodes[scrim + 1];
    try testing.expectEqual(alert_dialog.card_id, card.box.id);
    try testing.expectEqual(Tree.Rect{ .x = 290, .y = 210.5, .w = alert_dialog.width, .h = 179 }, card.rect);

    const stay_button = face(&tree, stay);
    const close_button = face(&tree, close);
    try testing.expect(close_button.rect.x > stay_button.rect.x);
    try testing.expectEqual(Theme.control, close_button.rect.h);
    try testing.expectEqual(Theme.dark.destructive.alpha(20), close_button.box.fill);
    try testing.expectEqual(Theme.dark.destructive.alpha(40), close_button.box.border);
    try testing.expectEqual(Theme.Color.transparent, stay_button.box.fill);
    try testing.expectEqual(Theme.dark.input, stay_button.box.border);

    const esc = textByBytes(&tree, "Esc").?;
    try testing.expect(stay_button.rect.contains(esc.rect.x + 1, esc.rect.y + 1));
    try testing.expectEqual(Theme.dark.muted, tree.nodes[esc.parent].box.fill);
    // Scrim, card, body_box, header, title, body, separator, footer, plus 5 + 3 button nodes = 16.
    try testing.expectEqual(16, tree.len);
    const sep = &tree.nodes[scrim + 6];
    try testing.expectEqual(Theme.dark.border, sep.box.fill);
    try testing.expectEqual(@as(f32, alert_dialog.width), sep.rect.w);
    try testing.expectEqual(@as(f32, Theme.border_width), sep.rect.h);

    // The ring slot is the button's parent. The focus started on Close.
    try testing.expect(tree.nodes[close_button.parent].box.border.a > 0);
    try testing.expectEqual(0, tree.nodes[stay_button.parent].box.border.a);

    try testing.expectEqual(alert_dialog.Target{ .action = close }, alert_dialog.hit(tree.hitTest(close_button.rect.x + 4, close_button.rect.y + 4)));
    try testing.expectEqual(alert_dialog.Target{ .action = stay }, alert_dialog.hit(tree.hitTest(stay_button.rect.x + 4, stay_button.rect.y + 4)));
    // The ring around a button belongs to it: a click there is not a click
    // on the card, which would drop the focus.
    const ring = tree.nodes[close_button.parent].rect;
    try testing.expectEqual(alert_dialog.Target{ .action = close }, alert_dialog.hit(tree.hitTest(ring.x + 1, ring.y + 1)));
    try testing.expectEqual(alert_dialog.Target.card, alert_dialog.hit(tree.hitTest(card.rect.x + 4, card.rect.y + 4)));
    try testing.expectEqual(alert_dialog.Target.scrim, alert_dialog.hit(tree.hitTest(4, 4)));
    try testing.expectEqual(null, alert_dialog.hit(Id.none));
}

test "dialog: a button is taken when the pointer is let go on it" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });
    try testing.expectEqual(Outcome.quiet, update(&state, .release));

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .press = close }));
    try testing.expectEqual(close, state.pressed);
    try testing.expectEqual(close, state.hover);
    try testing.expectEqual(dialog.Phase{ .entering = 0 }, state.phase);

    // Off the button it no longer looks pressed, and letting go there
    // takes nothing.
    try testing.expectEqual(Outcome.redraw, update(&state, .{ .pointer = alert_dialog.no_action }));
    try testing.expectEqual(Outcome.quiet, update(&state, .release));
    try testing.expectEqual(alert_dialog.no_action, state.pressed);

    try testing.expectEqual(Outcome.redraw, update(&state, .{ .press = close }));
    try testing.expectEqual(Outcome{ .chosen = close }, update(&state, .release));
    try testing.expectEqual(dialog.Phase.closed, state.phase);
    try testing.expectEqual(alert_dialog.no_action, state.pressed);

    // A dismissing button starts the fade on release.
    _ = update(&state, .{ .open = sample() });
    _ = update(&state, .{ .press = stay });
    try testing.expectEqual(Outcome.redraw, update(&state, .release));
    try testing.expect(state.phase == .leaving);
    // No input while it leaves.
    try testing.expectEqual(Outcome.quiet, update(&state, .{ .press = close }));
}

test "dialog: media is an icon in a box above the title" {
    var state: State = .empty;
    _ = update(&state, .{ .open = .{ .media = icons.alert_triangle, .title = "Close?", .actions = &sample_actions } });
    _ = update(&state, .{ .tick = Theme.duration });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try tree.layout(measurer, 1000, 600);

    // Scrim, card, body_box, header, then the box and its icon, then the title.
    const box = tree.nodes[scrim + 4];
    const icon = tree.nodes[scrim + 5];
    const title = tree.nodes[scrim + 6];
    try testing.expectEqual(Theme.dark.destructive.alpha(20), box.box.fill);
    try testing.expectEqual(alert_dialog.media_box, box.rect.w);
    try testing.expectEqual(alert_dialog.media_box, box.rect.h);
    try testing.expectEqual(icons.alert_triangle, icon.content.icon.codepoint);
    try testing.expectEqual(Theme.dark.destructive, icon.content.icon.color);
    try testing.expectEqual(box.rect.x + (alert_dialog.media_box - alert_dialog.media_icon) / 2, icon.rect.x);
    try testing.expectEqual(box.rect.y + box.rect.h + dialog.header_gap, title.rect.y);

    // A later request without media shows none.
    _ = update(&state, .{ .take = close });
    _ = update(&state, .{ .open = sample() });
    try testing.expectEqual(0, state.media);
}

test "dialog: a window narrower than the card shrinks it and keeps a margin" {
    var state: State = .empty;
    _ = update(&state, .{ .open = sample() });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try tree.layout(measurer, 360, 600);

    const card = tree.nodes[scrim + 1].rect;
    try testing.expectEqual(dialog.margin, card.x);
    try testing.expectEqual(360 - 2 * dialog.margin, card.w);
}

test "dialog: each variant has its look, and hover changes the fill" {
    const three = [_]alert_dialog.Action{
        .{ .label = "Discard", .variant = .destructive },
        .{ .label = "Cancel", .role = .dismiss },
        .{ .label = "Save", .variant = .primary },
    };
    var state: State = .empty;
    _ = update(&state, .{ .open = .{ .title = "Save changes?", .actions = &three } });
    _ = update(&state, .{ .tick = Theme.duration });
    const theme = &Theme.light;

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    _ = try alert_dialog.view(&state, &tree, theme);
    try testing.expectEqual(theme.destructive.alpha(10), face(&tree, 0).box.fill);
    try testing.expectEqual(Theme.Color.transparent, face(&tree, 1).box.fill);
    try testing.expectEqual(theme.primary, face(&tree, 2).box.fill);
    try testing.expectEqual(theme.primary_foreground, textByBytes(&tree, "Save").?.content.text.color);
    // Three buttons without key caps: 7 nodes before them (no body), 3 each.
    try testing.expectEqual(16, tree.len);

    _ = update(&state, .{ .pointer = 1 });
    tree.reset();
    _ = try alert_dialog.view(&state, &tree, theme);
    try testing.expectEqual(theme.accent, face(&tree, 1).box.fill);
    _ = update(&state, .{ .pointer = 2 });
    tree.reset();
    _ = try alert_dialog.view(&state, &tree, theme);
    try testing.expectEqual(theme.primary.alpha(90), face(&tree, 2).box.fill);
    try testing.expectEqual(Theme.Color.transparent, face(&tree, 1).box.fill);
}

test "dialog: long texts are cut between code points, and its size" {
    var state: State = .empty;
    const long_label = "a" ** 47 ++ "\u{e9}tail";
    _ = update(&state, .{ .open = .{ .title = "t", .actions = &.{.{ .label = long_label, .key_cap = "Backspace" }} } });
    try testing.expectEqualStrings("a" ** 47, state.label(0));
    try testing.expectEqual(1, state.count);

    // Reported in the ticket: three buttons of 60 bytes and 256 of text.
    try testing.expectEqual(60, @sizeOf(@FieldType(State, "buttons")) / alert_dialog.actions_max);
    try testing.expectEqual(468, @sizeOf(State));
}

test "dialog: option configures position, dimensions, and fallback scrim alpha" {
    var state: State = .{
        .motion = .none,
        .option = .{
            .width = 360,
            .position = .top_center,
            .margin = 30,
            .padding = 18,
            .gap = 12,
            .scrim_alpha = 64,
        },
    };
    _ = update(&state, .{ .open = sample() });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try tree.layout(measurer, 1000, 600);

    const scrim_node = tree.nodes[scrim];
    const card = tree.nodes[scrim + 1];
    const body_box = tree.nodes[scrim + 2];
    const footer_box = tree.nodes[scrim + 7];
    try testing.expectEqual(@as(u8, 64), scrim_node.box.fill.a);
    try testing.expectEqual(@as(f32, 360), card.rect.w);
    try testing.expectEqual(@as(f32, 30), card.rect.y);
    try testing.expectEqual(Tree.Edges.all(18), body_box.box.padding);
    try testing.expectEqual(@as(u16, 12), body_box.box.gap);
    try testing.expectEqual(Tree.Edges.symmetric(18, 12), footer_box.box.padding);

    // Explicit per-request scrim_alpha overrides the live option fallback.
    state.option.scrim_alpha = 180;
    tree.reset();
    const scrim1 = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try testing.expectEqual(@as(u8, 180), tree.nodes[scrim1].box.fill.a);

    var overridden: State = .{
        .motion = .none,
        .option = .{ .scrim_alpha = 64 },
    };
    var req = sample();
    req.scrim_alpha = 200;
    _ = update(&overridden, .{ .open = req });
    var tree2 = fixture.tree();
    const scrim2 = (try alert_dialog.view(&overridden, &tree2, &Theme.dark)).?;
    try testing.expectEqual(@as(u8, 200), tree2.nodes[scrim2].box.fill.a);

    // Live option.media can show, replace, or hide the dialog's icon.
    overridden.option.media = .info;
    tree2.reset();
    _ = try alert_dialog.view(&overridden, &tree2, &Theme.dark);
    var saw_info = false;
    for (tree2.items()) |node| {
        if (node.content == .icon and node.content.icon.codepoint == icons.info) saw_info = true;
    }
    try testing.expect(saw_info);

    overridden.option.media = .none;
    tree2.reset();
    _ = try alert_dialog.view(&overridden, &tree2, &Theme.dark);
    for (tree2.items()) |node| {
        try testing.expect(node.content != .icon);
    }
}

test "dialog: narrow widths wrap footer buttons without wrapping labels" {
    const actions = [_]alert_dialog.Action{
        .{ .label = "Cancel", .key_cap = "Esc", .role = .dismiss },
        .{ .label = "Close window", .variant = .destructive },
    };
    var state: State = .{
        .motion = .none,
        .option = .{ .width = 240 },
    };
    _ = update(&state, .{ .open = .{
        .media = icons.alert_triangle,
        .title = "Close this window?",
        .body = "Previewing narrow footer.",
        .actions = &actions,
    } });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.view(&state, &tree, &Theme.dark)).?;
    try tree.layout(measurer, 1000, 600);

    const card = tree.nodes[scrim + 1].rect;
    try testing.expectEqual(@as(f32, 240), card.w);

    const cancel_face = face(&tree, 0);
    const close_face = face(&tree, 1);
    const right_edge = card.x + card.w - @as(f32, @floatFromInt(state.option.padding + Theme.dark.ring_width));
    // Wrapped onto separate rows at intrinsic button width, right-aligned.
    try testing.expect(close_face.rect.y >= cancel_face.rect.y + cancel_face.rect.h + @as(f32, @floatFromInt(@import("button.zig").gap)));
    try testing.expectEqual(right_edge, cancel_face.rect.x + cancel_face.rect.w);
    try testing.expectEqual(right_edge, close_face.rect.x + close_face.rect.w);
    try testing.expect(close_face.rect.w < 240 - 2 * @as(f32, @floatFromInt(state.option.padding)));

    const close_label = textByBytes(&tree, "Close window").?;
    try testing.expectEqual(@as(u16, 1), close_label.content.text.line_count);
    try testing.expectEqual(@as(f32, Theme.control), close_face.rect.h);
}

test "dialog: buttons fill the card at a 320px window width" {
    const actions = [_]alert_dialog.Action{
        .{ .label = "Cancel", .key_cap = "Esc", .role = .dismiss },
        .{ .label = "Close window", .variant = .destructive },
    };
    var state: State = .{ .motion = .none };
    _ = update(&state, .{ .open = .{
        .title = "Close this window?",
        .body = "This will end the active shell session.",
        .actions = &actions,
    } });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.viewIn(&state, &tree, &Theme.dark, 320)).?;
    try tree.layout(measurer, 320, 500);

    const card = tree.nodes[scrim + 1].rect;
    const cancel = face(&tree, 0).rect;
    const close_face = face(&tree, 1).rect;

    try testing.expect(close_face.y >= cancel.y + cancel.h);
    try testing.expect(cancel.w >= card.w - 40);
    try testing.expect(close_face.w >= card.w - 40);
    try testing.expect(cancel.x >= card.x);
    try testing.expect(cancel.x + cancel.w <= card.x + card.w + 0.5);
    try testing.expect(close_face.x >= card.x);
    try testing.expect(close_face.x + close_face.w <= card.x + card.w + 0.5);
}

test "dialog: narrow viewport stacks full-width buttons inside the card" {
    const actions = [_]alert_dialog.Action{
        .{ .label = "Cancel", .key_cap = "Esc", .role = .dismiss },
        .{ .label = "Close window", .variant = .destructive },
    };
    var state: State = .{ .motion = .none };
    _ = update(&state, .{ .open = .{
        .title = "Close this window?",
        .body = "This will end the active shell session.",
        .actions = &actions,
    } });

    var fixture: Fixture = .{};
    var tree = fixture.tree();
    const scrim = (try alert_dialog.viewIn(&state, &tree, &Theme.dark, 180)).?;
    try tree.layout(measurer, 180, 500);

    const card = tree.nodes[scrim + 1].rect;
    const cancel_face = face(&tree, 0).rect;
    const close_face = face(&tree, 1).rect;

    try testing.expect(close_face.y >= cancel_face.y + cancel_face.h);
    try testing.expect(cancel_face.x >= card.x);
    try testing.expect(cancel_face.x + cancel_face.w <= card.x + card.w + 0.5);
    try testing.expect(close_face.x >= card.x);
    try testing.expect(close_face.x + close_face.w <= card.x + card.w + 0.5);
    // Key cap is omitted below 220px so labels keep room to breathe.
    try testing.expectEqual(@as(?*const Tree.Node, null), textByBytes(&tree, "Esc"));

    // At extreme narrow widths (e.g. 110px), buttons stay single-line and
    // ellipsize cleanly inside their padded face without overflowing.
    tree.reset();
    const scrim_xs = (try alert_dialog.viewIn(&state, &tree, &Theme.dark, 110)).?;
    try tree.layout(measurer, 110, 500);
    const card_xs = tree.nodes[scrim_xs + 1].rect;
    const close_xs_face = face(&tree, 1).rect;
    const close_xs_label = textByBytes(&tree, "Close window").?;
    const close_xs_line = tree.lines.buffer[close_xs_label.content.text.first_line];
    try testing.expectEqual(@as(u16, 1), close_xs_label.content.text.line_count);
    try testing.expect(close_xs_face.x + close_xs_face.w <= card_xs.x + card_xs.w + 0.5);
    try testing.expect(close_xs_line.width <= close_xs_face.w - 2 * @as(f32, @floatFromInt(@import("button.zig").Size.xs.pad())) + 0.5);
}
