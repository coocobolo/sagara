//! A dialog that interrupts with one question and stays until it is
//! answered, built from the parts in `dialog.zig`: an optional icon, a
//! title, an optional body and one to three `Action`s. An action whose role
//! is `dismiss` cancels; one whose role is `choose` answers.
//!
//! What opens it is the `open` event. The quit prompt is its first caller.
//!
//! `State` is plain data, `update` is the only code that changes it and
//! `view` writes its nodes (ADR 0009). Nothing allocates.
//!
//! The caller turns keys and clicks into events and acts on the outcome.
//! Choosing an action closes the dialog at once and reports which;
//! dismissing fades it out, and it takes no more input from then on. A
//! button is taken when the pointer is let go on it, not when it goes
//! down, so moving off before letting go takes nothing.

const std = @import("std");
const assert = std.debug.assert;

const Theme = @import("Theme.zig");
const button = @import("button.zig");
const dialog = @import("dialog.zig");
const focus = @import("focus.zig");
const icons = @import("icons.zig");
const motion = @import("motion.zig");
const text = @import("text.zig");
const Tree = @import("Tree.zig");
const Id = Tree.Id;
const Index = Tree.Index;

/// The card's width in logical pixels, padding included. A narrower window
/// shrinks it.
pub const width = 420;

pub const Media = enum(u8) {
    request,
    warning,
    info,
    err,
    none,

    pub fn codepoint(self: Media, fallback: u21) u21 {
        return switch (self) {
            .request => fallback,
            .warning => icons.alert_triangle,
            .info => icons.info,
            .err => icons.circle_x,
            .none => icons.none,
        };
    }
};

pub const Option = struct {
    width: f32 = width,
    position: dialog.Position = .center,
    margin: u8 = dialog.margin,
    padding: u8 = dialog.padding,
    gap: u8 = dialog.gap,
    scrim_alpha: ?u8 = null,
    media: Media = .request,
};

pub const actions_max = 3;
pub const title_capacity = 96;
pub const body_capacity = 160;
pub const label_capacity = 48;
pub const key_cap_capacity = 8;

pub const scrim_id = Id.of("dialog.scrim");
pub const card_id = Id.of("dialog");

/// The id of the button of action `index`.
pub fn actionId(index: u8) Id {
    return Id.of("dialog.action").item(index);
}

/// No action: the value of `State.focus` and `State.hover` when no button
/// has the focus or the pointer.
pub const no_action = actions_max;

/// What taking a button does.
pub const Role = enum(u8) {
    /// Reports `Outcome.chosen` with the action's index.
    choose,
    /// Dismisses the dialog, as Esc does.
    dismiss,
};

/// One button of a request. The texts are copied.
pub const Action = struct {
    label: []const u8,
    variant: button.Variant = .outline,
    role: Role = .choose,
    /// The key that takes this action, shown in a cap after the label
    /// ("Esc"). Empty for none. Display only: the caller binds the key.
    key_cap: []const u8 = "",
};

pub const State = struct {
    const Button = struct {
        variant: button.Variant,
        role: Role,
        label_len: u8,
        key_cap_len: u8,
        label_bytes: [label_capacity]u8,
        key_cap_bytes: [key_cap_capacity]u8,

        fn label(self: *const Button) []const u8 {
            return self.label_bytes[0..self.label_len];
        }

        fn keyCap(self: *const Button) []const u8 {
            return self.key_cap_bytes[0..self.key_cap_len];
        }
    };

    phase: dialog.Phase = .closed,
    /// The action with the focus ring, taken by `activate`; `no_action`
    /// for none, when `activate` does nothing.
    focus: u8 = no_action,
    /// The action under the pointer, or `no_action`.
    hover: u8 = no_action,
    /// The action the pointer went down on and has not let go of, or
    /// `no_action`. It looks pressed while the pointer is still over it.
    pressed: u8 = no_action,
    /// Buttons in use: `buttons[0..count]`, drawn left to right.
    count: u8 = 0,
    /// Set by the owner, from the user's setting.
    motion: motion.Mode = .full,
    /// Enter/leave duration from `[ui] animation_duration`.
    duration_ms: u16 = Theme.duration,
    /// Backdrop opacity (0-255), or null for the theme default.
    scrim_alpha: ?u8 = null,
    option: Option = .{},
    /// The icon above the title, or 0 for none.
    media: u21 = 0,
    title_len: u8 = 0,
    body_len: u8 = 0,
    title_bytes: [title_capacity]u8 = undefined,
    body_bytes: [body_capacity]u8 = undefined,
    buttons: [actions_max]Button = undefined,

    pub const empty: State = .{};

    pub fn title(self: *const State) []const u8 {
        return self.title_bytes[0..self.title_len];
    }

    pub fn body(self: *const State) []const u8 {
        return self.body_bytes[0..self.body_len];
    }

    /// The label of action `index`.
    pub fn label(self: *const State, index: u8) []const u8 {
        return self.buttons[index].label();
    }
};

/// What to ask. Every text is copied and cut at its capacity on a code
/// point boundary, so nothing needs to outlive the call.
/// The edge of the box the media icon sits in, and of the icon itself.
pub const media_box = 40;
pub const media_icon = 24;

pub const Request = struct {
    /// An icon above the title: a code point of `icons.zig`, or 0 for
    /// none.
    media: u21 = 0,
    title: []const u8,
    /// Wrapped to the card's width; a line feed starts a new line. Empty
    /// for no body.
    body: []const u8 = "",
    /// One to `actions_max` buttons, left to right. By convention the
    /// action the dialog is about comes last.
    actions: []const Action,
    /// The action that starts with the focus, or `no_action`.
    focus: u8 = no_action,
    /// Backdrop opacity (0-255), or null for the theme default.
    scrim_alpha: ?u8 = null,
};

/// Lines of wrapped text one view needs at most. A text yields one line
/// more than it has line breaks, so at most one more than it has bytes.
pub const line_max = title_capacity + 1 + body_capacity + 1 + actions_max * (label_capacity + 1 + key_cap_capacity + 1);

/// The part of the dialog a point is over.
pub const Target = union(enum) {
    scrim,
    /// The card, beside its buttons.
    card,
    /// The button of this action.
    action: u8,
};

pub const Event = union(enum) {
    open: Request,
    /// This many milliseconds passed.
    tick: u32,
    /// The pointer is over this action's button now, or over none
    /// (`no_action`).
    pointer: u8,
    focus: focus.Direction,
    /// Take the focused action.
    activate,
    /// Take the focus off the buttons, as a click beside them does.
    blur,
    /// Close without choosing: Esc, or a click outside.
    dismiss,
    /// The pointer went down on this action's button.
    press: u8,
    /// The pointer was let go: takes the pressed action if the pointer is
    /// still over its button.
    release,
    /// Take this action, as its key does.
    take: u8,
};

/// What an event did, for the caller to act on.
pub const Outcome = union(enum) {
    /// Nothing: the event did not apply, or changed nothing on screen.
    quiet,
    /// The view changed; a redraw is due.
    redraw,
    /// This action was chosen. The dialog is closed and a redraw is due.
    chosen: u8,
    /// The fade-out ended. The dialog is closed and a redraw is due.
    closed,
};

/// Applies `event` and returns what it did. This is the only function that
/// changes a `State`.
pub fn update(state: *State, event: Event) Outcome {
    return switch (event) {
        .open => |request| open(state, request),
        .tick => |dt_ms| tick(state, dt_ms),
        .pointer => |index| hoverAt(state, index),
        .focus => |direction| move(state, direction),
        .activate => if (state.focus == no_action) .quiet else take(state, state.focus),
        .blur => blur(state),
        .dismiss => beginLeave(state),
        .press => |index| press(state, index),
        .release => release(state),
        .take => |index| take(state, index),
    };
}

fn open(self: *State, request: Request) Outcome {
    assert(request.actions.len >= 1 and request.actions.len <= actions_max);
    assert(request.focus < request.actions.len or request.focus == no_action);
    if (!self.phase.enter(self.motion, self.duration_ms)) return .quiet;
    self.focus = request.focus;
    self.hover = no_action;
    self.pressed = no_action;
    self.scrim_alpha = request.scrim_alpha;
    self.media = request.media;
    self.title_len = put(request.title, &self.title_bytes);
    self.body_len = put(request.body, &self.body_bytes);
    self.count = @intCast(request.actions.len);
    for (request.actions, self.buttons[0..self.count]) |action, *stored| {
        stored.variant = action.variant;
        stored.role = action.role;
        stored.label_len = put(action.label, &stored.label_bytes);
        stored.key_cap_len = put(action.key_cap, &stored.key_cap_bytes);
    }
    return .redraw;
}

fn tick(self: *State, dt_ms: u32) Outcome {
    switch (self.phase.tick(self.motion, dt_ms, self.duration_ms)) {
        .quiet => return .quiet,
        .redraw => return .redraw,
        .closed => {
            self.hover = no_action;
            self.pressed = no_action;
            return .closed;
        },
    }
}

fn hoverAt(self: *State, index: u8) Outcome {
    if (!self.phase.acceptsInput()) return .quiet;
    const over = if (index < self.count) index else no_action;
    if (self.hover == over) return .quiet;
    self.hover = over;
    return .redraw;
}

fn move(self: *State, direction: focus.Direction) Outcome {
    if (!self.phase.acceptsInput()) return .quiet;
    const before = self.focus;
    self.focus = focus.move(before, self.count, direction);
    return if (self.focus == before) .quiet else .redraw;
}

fn blur(self: *State) Outcome {
    if (!self.phase.acceptsInput()) return .quiet;
    if (self.focus == no_action) return .quiet;
    self.focus = no_action;
    return .redraw;
}

fn press(self: *State, index: u8) Outcome {
    if (!self.phase.acceptsInput() or index >= self.count) return .quiet;
    // The pointer is over the button it went down on, whether or not a
    // move said so before.
    self.hover = index;
    self.pressed = index;
    return .redraw;
}

fn release(self: *State) Outcome {
    const index = self.pressed;
    if (index == no_action) return .quiet;
    self.pressed = no_action;
    // Moved off first: the button already looks unpressed.
    if (self.hover != index) return .quiet;
    return switch (take(self, index)) {
        // The pressed look is gone even if taking did nothing.
        .quiet => .redraw,
        else => |outcome| outcome,
    };
}

fn take(self: *State, index: u8) Outcome {
    if (!self.phase.acceptsInput() or index >= self.count) return .quiet;
    switch (self.buttons[index].role) {
        .dismiss => return beginLeave(self),
        .choose => {
            self.phase = .closed;
            self.hover = no_action;
            self.pressed = no_action;
            return .{ .chosen = index };
        },
    }
}

fn beginLeave(self: *State) Outcome {
    if (!self.phase.leave(self.motion, self.duration_ms)) return .quiet;
    self.hover = no_action;
    self.pressed = no_action;
    return .redraw;
}

fn put(bytes: []const u8, dest: []u8) u8 {
    const len = text.cut(bytes, dest.len);
    @memcpy(dest[0..len], bytes[0..len]);
    return @intCast(len);
}

fn hasDestructiveAction(self: *const State) bool {
    for (self.buttons[0..self.count]) |action| {
        if (action.variant == .destructive) return true;
    }
    return false;
}

/// Most nodes one view writes: the dialog's parts, the content wrapper, the
/// media box and its icon, the title, the body, the separator and the buttons.
pub const node_max = dialog.node_max + 6 + actions_max * button.node_max;

/// Logical viewport width below which dialog action buttons stack vertically
/// at full card width so labels never overflow the card edge. A 320px window
/// has only ~240px inside the card after margins and padding, so two default
/// buttons plus their gap need the stacked layout there.
pub const narrow_width: f32 = 360;

/// Writes the dialog as one root, the scrim, and returns it, or null when
/// the dialog is closed and nothing was written. The texts point into
/// `state`: rebuild the view after every `update`.
pub fn view(state: *const State, tree: *Tree, theme: *const Theme) Tree.Error!?Index {
    return viewIn(state, tree, theme, width);
}

/// Like `view`, adapting padding and stacking footer buttons on narrow
/// viewports (`viewport_width < narrow_width`).
pub fn viewIn(state: *const State, tree: *Tree, theme: *const Theme, viewport_width: f32) Tree.Error!?Index {
    if (state.phase == .closed) return null;
    const presence = state.phase.presence(state.motion, state.duration_ms);
    const narrow = viewport_width < narrow_width;
    const compact = viewport_width < 220;
    const card_margin: u8 = if (compact) @min(state.option.margin, 4) else if (narrow) @min(state.option.margin, 8) else state.option.margin;
    const card_padding: u8 = if (compact) @min(state.option.padding, 8) else if (narrow) @min(state.option.padding, 14) else state.option.padding;

    const frame = try dialog.openScrimCard(tree, theme, .{
        .scrim_id = scrim_id,
        .card_id = card_id,
        .width = state.option.width,
        .presence = presence,
        .scrim_alpha = state.scrim_alpha orelse state.option.scrim_alpha,
        .position = state.option.position,
        .margin = card_margin,
        .padding = card_padding,
        .gap = state.option.gap,
    }, .zero, 0);
    const body_box = try tree.open(.{
        .width = .fill,
        .padding = .all(card_padding),
        .gap = state.option.gap,
    });
    const header = try dialog.header(tree);
    const media = state.option.media.codepoint(state.media);
    if (media != 0) {
        const destructive_media = hasDestructiveAction(state);
        const media_fill = if (destructive_media)
            theme.destructive.alpha(if (theme.isDark()) 20 else 10)
        else
            theme.muted;
        const media_fg = if (destructive_media) theme.destructive else theme.foreground;
        const box = try tree.open(.{
            .width = .{ .fixed = media_box },
            .height = .{ .fixed = media_box },
            .main = .center,
            .cross = .center,
            .fill = media_fill.fade(presence),
            .radius = Theme.radius_md,
        });
        _ = try tree.icon(.{ .codepoint = media, .color = media_fg.fade(presence), .size = media_icon });
        tree.close(box);
    }
    if (compact) {
        _ = try tree.text(state.title(), .{
            .color = theme.foreground.fade(presence),
            .style = .sm_medium,
            .width = .fill,
        });
        if (state.body_len > 0) {
            _ = try tree.text(state.body(), .{
                .color = theme.muted_foreground.fade(presence),
                .style = .xs,
                .width = .fill,
            });
        }
    } else {
        try dialog.title(tree, theme, state.title(), presence);
        if (state.body_len > 0) try dialog.description(tree, theme, state.body(), presence);
    }
    tree.close(header);
    tree.close(body_box);
    try dialog.separator(tree, theme, presence);
    const footer_v: u8 = if (compact) 8 else @max(12, @min(card_padding, state.option.gap));
    const footer = if (narrow)
        try dialog.footerStacked(tree, .symmetric(card_padding, footer_v))
    else
        try dialog.footerPadded(tree, .symmetric(card_padding, footer_v));
    const btn_size: button.Size = if (compact) .xs else if (narrow) .sm else .default;
    for (state.buttons[0..state.count], 0..) |*action, index| {
        try button.view(tree, theme, .{
            .id = actionId(@intCast(index)),
            .label = action.label(),
            .key_cap = if (compact) "" else action.keyCap(),
            .variant = action.variant,
            .size = btn_size,
            .state = if (state.hover != index) .normal else if (state.pressed == index) .pressed else .hovered,
            .focused = state.focus == index,
            .fill_width = narrow,
            .presence = presence,
        });
    }
    tree.close(footer);
    dialog.close(tree, frame);
    return frame.scrim;
}

/// The part of the dialog that node `id` belongs to, or null for a node
/// of another surface. Pass what `Tree.hitTest` returned.
pub fn hit(id: Id) ?Target {
    if (id == scrim_id) return .scrim;
    if (id == card_id) return .card;
    for (0..actions_max) |index| {
        if (id == actionId(@intCast(index))) return .{ .action = @intCast(index) };
    }
    return null;
}
