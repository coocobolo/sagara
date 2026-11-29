//! Client-side window decoration panel built on `kit/Tree.zig` (ADR 0019).
//! Pure view and hit-testing: owns no I/O, no platform handle, and allocates
//! nothing. The host (`App.zig` or `tool/host.zig`) translates hit actions into
//! native `platform.Window` handoff calls.

const std = @import("std");

const chrome = @import("../chrome.zig");
const Theme = @import("Theme.zig");
const button = @import("button.zig");
const icons = @import("icons.zig");
const text = @import("text.zig");
const Tree = @import("Tree.zig");
const Id = Tree.Id;
const Index = Tree.Index;

/// Default logical height of the decoration panel in logical pixels.
pub const height: f32 = 34;

/// Width of the inner resize hit-zone on floating Linux windows (logical px).
pub const resize_border: f32 = 5;

/// Horizontal padding inside the bar.
pub const pad_x: f32 = 10;

/// Space between adjacent window control buttons.
pub const button_gap: f32 = 4;

/// Size of each square control button (logical px).
pub const button_size: f32 = @floatFromInt(button.Size.xs.height());

/// Maximum double-click pointer drift in logical pixels.
pub const double_click_max_distance: f32 = 4.0;

pub const bar_id = Id.of("titlebar.bar");
pub const minimize_id = Id.of("titlebar.minimize");
pub const maximize_id = Id.of("titlebar.maximize");
pub const close_id = Id.of("titlebar.close");

/// Most nodes one titlebar writes: bar container, optional left inset spacer,
/// title text, spacer, controls row, 3 control buttons, and bottom border line.
pub const node_max: usize = 6 + 3 * button.node_max;

/// Most wrapped text lines one titlebar writes (single-line title).
pub const line_max: usize = 1;

/// Window-control actions shown in the decoration panel.
pub const ButtonKind = enum(u8) {
    minimize,
    maximize,
    close,

    pub fn id(self: ButtonKind) Id {
        return switch (self) {
            .minimize => minimize_id,
            .maximize => maximize_id,
            .close => close_id,
        };
    }
};

/// Result of hit-testing a logical pointer coordinate `(x, y)` against the
/// window chrome.
pub const HitRegion = union(enum) {
    resize: chrome.ResizeEdge,
    button: ButtonKind,
    drag_area,
    content,
};

/// Active logical height of the titlebar, or `0` when server-side, borderless,
/// or fullscreen.
pub fn effectiveHeight(mode: chrome.Decoration.Mode, state: chrome.State, insets: chrome.Insets) f32 {
    if (mode != .client or state.fullscreen) return 0;
    return @max(height, insets.top);
}

/// Whether the panel should render its own close/minimize/maximize controls.
/// Suppressed when the OS draws native traffic lights inside `insets`.
pub fn showsControls(insets: chrome.Insets) bool {
    return !insets.hasNativeControls();
}

/// Pure hit-test of logical pointer `(x, y)` in a window of logical size
/// `(win_w, win_h)`. Priority:
/// 1. Inner resize border (floating non-native-inset windows only)
/// 2. Visible window control buttons
/// 3. Empty titlebar drag area
/// 4. Window content below the bar
pub fn hitTest(
    x: f32,
    y: f32,
    win_w: f32,
    win_h: f32,
    mode: chrome.Decoration.Mode,
    state: chrome.State,
    capabilities: chrome.Capabilities,
    insets: chrome.Insets,
) HitRegion {
    const bar_h = effectiveHeight(mode, state, insets);
    if (bar_h <= 0 or win_w <= 0 or win_h <= 0) return .content;

    if (state.isResizableChrome() and !insets.hasNativeControls()) {
        if (hitResizeEdge(x, y, win_w, win_h)) |edge| {
            return .{ .resize = edge };
        }
    }

    if (y < 0 or y >= bar_h or x < 0 or x >= win_w) return .content;

    if (showsControls(insets)) {
        if (hitControlButton(x, y, win_w, bar_h, capabilities)) |kind| {
            return .{ .button = kind };
        }
    }

    return .drag_area;
}

fn hitResizeEdge(x: f32, y: f32, win_w: f32, win_h: f32) ?chrome.ResizeEdge {
    if (x < 0 or y < 0 or x >= win_w or y >= win_h) return null;
    const left = x < resize_border;
    const right = x >= win_w - resize_border;
    const top = y < resize_border;
    const bottom = y >= win_h - resize_border;

    if (top and left) return .top_left;
    if (top and right) return .top_right;
    if (bottom and left) return .bottom_left;
    if (bottom and right) return .bottom_right;
    if (top) return .top;
    if (bottom) return .bottom;
    if (left) return .left;
    if (right) return .right;
    return null;
}

fn hitControlButton(
    x: f32,
    y: f32,
    win_w: f32,
    bar_h: f32,
    capabilities: chrome.Capabilities,
) ?ButtonKind {
    const top = (bar_h - button_size) * 0.5;
    if (y < top or y >= top + button_size) return null;

    var right = win_w - pad_x;
    const order = [_]struct { kind: ButtonKind, visible: bool }{
        .{ .kind = .close, .visible = true },
        .{ .kind = .maximize, .visible = capabilities.maximize },
        .{ .kind = .minimize, .visible = capabilities.minimize },
    };
    for (order) |entry| {
        if (!entry.visible) continue;
        const left = right - button_size;
        if (x >= left and x < right) return entry.kind;
        right = left - button_gap;
    }
    return null;
}

/// Tracks titlebar empty-area double-clicks for toggling maximize.
pub const DoubleClick = struct {
    last_ms: u64 = 0,
    last_x: f32 = 0,
    last_y: f32 = 0,
    has_last: bool = false,

    pub const empty: DoubleClick = .{};

    /// Records a click at `(x, y)` at monotonic time `now_ms`. Returns true
    /// when it completes a double-click within `interval_ms` and
    /// `double_click_max_distance`, then resets so a triple-click does not
    /// fire again.
    pub fn record(self: *DoubleClick, now_ms: u64, x: f32, y: f32, interval_ms: u32) bool {
        if (self.has_last) {
            const dt = now_ms -| self.last_ms;
            const dx = @abs(x - self.last_x);
            const dy = @abs(y - self.last_y);
            if (dt <= interval_ms and dx <= double_click_max_distance and dy <= double_click_max_distance) {
                self.has_last = false;
                return true;
            }
        }
        self.last_ms = now_ms;
        self.last_x = x;
        self.last_y = y;
        self.has_last = true;
        return false;
    }

    /// Clears any pending first click (for example, when clicking a button).
    pub fn reset(self: *DoubleClick) void {
        self.has_last = false;
    }
};

pub const ViewOptions = struct {
    title: []const u8,
    width: f32,
    state: chrome.State,
    capabilities: chrome.Capabilities,
    insets: chrome.Insets,
    hovered: ?ButtonKind = null,
    pressed: ?ButtonKind = null,
};

/// Writes the titlebar nodes into `tree`. Caller must only call this when
/// `effectiveHeight` is non-zero.
pub fn view(tree: *Tree, theme: *const Theme, options: ViewOptions) Tree.Error!Index {
    const bar_h = @max(height, options.insets.top);
    const title_color = if (options.state.activated) theme.foreground else theme.muted_foreground;

    const root = try tree.open(.{
        .width = .fill,
        .height = .fill,
        .main = .start,
        .cross = .start,
    });
    const pad_left: u8 = @intFromFloat(std.math.clamp(@round(pad_x + options.insets.left), 0.0, 255.0));
    const pad_right: u8 = @intFromFloat(std.math.clamp(@round(pad_x + options.insets.right), 0.0, 255.0));
    const bar = try tree.open(.{
        .id = bar_id,
        .axis = .row,
        .width = .{ .fixed = options.width },
        .height = .{ .fixed = bar_h },
        .padding = .{
            .left = pad_left,
            .right = pad_right,
            .top = 0,
            .bottom = 0,
        },
        .gap = 8,
        .cross = .center,
        .fill = theme.card,
        .border = if (options.state.isResizableChrome()) theme.border else .transparent,
        .border_width = if (options.state.isResizableChrome()) Theme.border_width else 0,
    });

    _ = try tree.text(options.title, .{
        .style = .sm_medium,
        .color = title_color,
        .width = .fill,
    });

    if (showsControls(options.insets)) {
        const controls = try tree.open(.{
            .axis = .row,
            .cross = .center,
            .gap = button_gap,
        });
        if (options.capabilities.minimize) {
            try button.view(tree, theme, .{
                .id = minimize_id,
                .label = "-",
                .variant = .ghost,
                .size = .xs,
                .state = buttonState(.minimize, options.hovered, options.pressed),
            });
        }
        if (options.capabilities.maximize) {
            try button.view(tree, theme, .{
                .id = maximize_id,
                .label = if (options.state.maximized) "o" else "+",
                .variant = .ghost,
                .size = .xs,
                .state = buttonState(.maximize, options.hovered, options.pressed),
            });
        }
        try button.view(tree, theme, .{
            .id = close_id,
            .label = "",
            .icon = icons.x,
            .variant = .ghost,
            .size = .xs,
            .state = buttonState(.close, options.hovered, options.pressed),
        });
        tree.close(controls);
    }

    tree.close(bar);
    tree.close(root);
    return root;
}

fn buttonState(kind: ButtonKind, hovered: ?ButtonKind, pressed: ?ButtonKind) button.State {
    if (pressed == kind) return .pressed;
    if (hovered == kind) return .hovered;
    return .normal;
}
