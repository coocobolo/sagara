//! The UI kit's surfaces inside a terminal window (ADR 0009):
//! the persistent alert banner, toast stack, modal dialog and lock screen.
//! It owns the UI font, the painter, the node array and each surface's state,
//! and is what `App` talks to.
//!
//! One frame is `buildFrame` (view, layout, motion, paint into the
//! painter's instance array) and, after the terminal is drawn, `draw`.
//! Nothing allocates after `create`.
//!
//! The object points into itself (`tree` into `nodes` and `lines`), so it
//! lives on the heap and is never copied.

const KitOverlay = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const Atlas = @import("renderer/Atlas.zig");
const KitPainter = @import("renderer/KitPainter.zig");
const KitFont = @import("freetype/KitFont.zig");
const chrome = @import("chrome.zig");
const Theme = @import("kit/Theme.zig");
const memory = @import("kit/memory.zig");
const kit_motion = @import("kit/motion.zig");
const text = @import("kit/text.zig");
const kit_alert = @import("kit/alert.zig");
const alert_dialog = @import("kit/alert_dialog.zig");
const kit_lock = @import("kit/lock_screen.zig");
const toast = @import("kit/toast.zig");
const tooltip = @import("kit/tooltip.zig");
const icons = @import("kit/icons.zig");
const Tree = @import("kit/Tree.zig");
const kit_titlebar = @import("kit/titlebar.zig");
const kit_widget = @import("kit/wellbeing_widget.zig");
const Config = @import("config/Config.zig");
const Ui = Config.Ui;
const overlay_config = @import("config/overlay.zig");
const hyperlink = @import("config/hyperlink.zig");
const UrlTable = @import("term/UrlTable.zig");
const popup = @import("kit/popup.zig");

const log = std.log.scoped(.kit_overlay);

/// Nodes and lines of wrapped text one frame can hold: enough for the worst
/// combination of simultaneously visible surfaces (titlebar + alert banner +
/// toast stack + wellbeing widget + tooltip, or modal dialog / lock screen).
const base_node_capacity = @max(@max(kit_titlebar.node_max + kit_alert.node_max + toast.node_max + kit_widget.node_max + tooltip.nodes(1), alert_dialog.node_max), kit_lock.node_max);
/// Transparent layer, card, and one popup item row with its label.
const link_menu_node_max = 4;
/// How long the green "Copied" state stays before the menu closes.
const copy_success_hold_ms: u32 = 900;
const node_capacity = @max(base_node_capacity, link_menu_node_max);

/// Fixed maxima for the configurable URI tooltip layout. Config values are
/// clamped to these so the layout stays inside the buffers below.
const link_hint_max_lines = 16;
const link_hint_max_line_bytes = 256;
const link_hint_buffer_len = link_hint_max_lines * link_hint_max_line_bytes + text.ellipsis_bytes.len;
const base_line_capacity = @max(@max(kit_titlebar.line_max + kit_alert.line_max + toast.line_max + kit_widget.line_max + link_hint_max_lines, alert_dialog.line_max), kit_lock.line_max);
const line_capacity = base_line_capacity + 1;

pub const TitleBar = struct {
    mode: chrome.Decoration.Mode = .server,
    state: chrome.State = .empty,
    capabilities: chrome.Capabilities = .default,
    insets: chrome.Insets = .zero,
    hovered: ?kit_titlebar.ButtonKind = null,
    pressed: ?kit_titlebar.ButtonKind = null,
    title_buf: [128]u8 = @splat(0),
    title_len: u8 = 0,

    pub fn titleSlice(self: *const TitleBar) []const u8 {
        return self.title_buf[0..self.title_len];
    }

    pub fn setTitle(self: *TitleBar, title: []const u8) bool {
        const len: u8 = @intCast(@min(title.len, self.title_buf.len));
        if (len == self.title_len and std.mem.eql(u8, self.title_buf[0..len], title[0..len])) return false;
        @memcpy(self.title_buf[0..len], title[0..len]);
        self.title_len = len;
        return true;
    }
};

font: KitFont,
painter: KitPainter,
/// Lock screen and modal dialogs take the full frame under a scrim; alert
/// banner, toast stack and wellbeing widget share non-scrim frames.
nodes: [node_capacity]Tree.Node = undefined,
lines: [line_capacity]text.Line = undefined,
/// The last built frame, for hit-testing. Empty after `skipFrame`.
tree: Tree,
toasts: toast.State = .empty,
alert: kit_alert.State = .empty,
dialog: alert_dialog.State = .empty,
lock_screen: kit_lock.State = .empty,
wellbeing_widget: kit_widget.State = .empty,
/// Where each toast was last drawn.
table: memory.Table = .empty,
/// The URI text as wrapped for the tooltip. Lives here because the tree
/// borrows it until the next build.
link_hint_text: [link_hint_buffer_len]u8 = undefined,
/// Open only while the link context menu is showing.
link_menu: LinkMenu = .{},
/// Client-side decoration panel state, rendered when `mode == .client` and not fullscreen.
titlebar: TitleBar = .{},
/// Milliseconds ticked since the last built frame while a toast was
/// gliding: how far the glide advances in the next one. Time that passes
/// at rest does not count, or a glide that starts after a long rest would
/// be over in its first frame.
elapsed_ms: u32 = 0,
/// Whether the last built frame left a toast short of its place.
motion: toast.Motion = .settled,
color_scheme: Theme.ColorScheme = .auto,
/// Focus ring width/opacity from `[ui]`, applied to a theme copy per frame.
focus_ring_width: u8 = 3,
focus_ring_opacity: u8 = 50,
/// Tooltip card metrics from `[ui]`. Set by `configure`.
tooltip_metrics: tooltip.Metrics = .{},

pub const CreateError = Allocator.Error || @import("freetype/root.zig").FtError || @import("renderer/Shader.zig").Error;

/// Needs a current GL context. `scale` is the window's display scale.
pub fn create(gpa: Allocator, files: KitFont.Files, scale: f32) CreateError!*KitOverlay {
    const self = try gpa.create(KitOverlay);
    errdefer gpa.destroy(self);

    // Initialize every field directly in heap memory to avoid constructing a
    // 383 KB `KitOverlay` temporary (plus 190 KB `KitFont` and 161 KB
    // `KitPainter` temporaries) on `App.init`'s stack.
    self.nodes = undefined;
    self.lines = undefined;
    self.toasts = .empty;
    self.alert = .empty;
    self.dialog = .empty;
    self.lock_screen = .empty;
    self.wellbeing_widget = .empty;
    self.table = .empty;
    self.link_hint_text = undefined;
    self.link_menu = .{};
    self.titlebar = .{};
    self.elapsed_ms = 0;
    self.motion = .settled;
    self.color_scheme = .auto;
    self.focus_ring_width = 3;
    self.focus_ring_opacity = 50;
    self.tooltip_metrics = .{};

    try self.font.initInPlace(files, .{ .scale = scale });
    errdefer self.font.deinit();
    try self.painter.initInPlace();
    self.tree = .init(&self.nodes, &self.lines);
    return self;
}

pub fn destroy(self: *KitOverlay, gpa: Allocator) void {
    self.painter.deinit();
    self.font.deinit();
    gpa.destroy(self);
}

/// The link under the pointer. `wide` borrows the URI from the frame for the
/// one `buildFrame` call; the other styles copy it into a fixed buffer.
pub const LinkHint = struct {
    uri: []const u8,
    style: hyperlink.TargetStyle,
    layout: hyperlink.TooltipLayout,
    /// Logical pixels, relative to the window.
    x: f32,
    y: f32,
};

/// The open link context menu. The URI is bounded by `UrlTable.max_len`; the
/// tree borrows it until the next build.
pub const LinkMenu = struct {
    pub const Phase = union(enum) {
        closed,
        open,
        /// Elapsed milliseconds since copy succeeded; closes at `copy_success_hold_ms`.
        copied: u16,
    };

    phase: Phase = .closed,
    hover: bool = false,
    motion: kit_motion.Mode = .full,
    x: f32 = 0,
    y: f32 = 0,
    uri: [UrlTable.max_len]u8 = undefined,
    len: usize = 0,

    pub fn isOpen(self: *const LinkMenu) bool {
        return self.phase != .closed;
    }

    pub fn show(self: *LinkMenu, uri: []const u8, x: f32, y: f32) void {
        const n = @min(uri.len, self.uri.len);
        @memcpy(self.uri[0..n], uri[0..n]);
        self.len = n;
        self.x = x;
        self.y = y;
        self.phase = .open;
        self.hover = false;
    }

    pub fn markCopied(self: *LinkMenu) void {
        self.phase = .{ .copied = 0 };
    }

    pub fn close(self: *LinkMenu) void {
        self.phase = .closed;
        self.hover = false;
    }
};

pub const Options = struct {
    ui: Ui = .{},
    banner: kit_alert.Option = .{},
    toast: toast.Option = .{},
    dialog: alert_dialog.Option = .{},
    wellbeing_widget: kit_widget.Option = .{},

    /// Maps `[ui]` and window overlay config sections into `KitOverlay.Options`.
    pub fn fromConfig(ui: Ui, win: Config.Window) Options {
        return .{
            .ui = ui,
            .banner = .{
                .max_width = win.banner.max_width,
                .placement = win.banner.placement,
                .position = win.banner.position,
                .margin = win.banner.margin,
                .padding = win.banner.padding,
                .drop = win.banner.slide_distance,
            },
            .toast = .{
                .width = win.toast.width,
                .scale_step = win.toast.scale_step,
                .position = win.toast.position,
                .layout = win.toast.layout,
                .margin = win.toast.margin,
                .padding = win.toast.padding,
                .gap = win.toast.gap,
                .peek = win.toast.peek,
                .rise_distance = win.toast.rise_distance,
                .glide_ms = win.toast.glide_ms,
            },
            .dialog = .{
                .width = win.alert_dialog.width,
                .position = win.modal.position,
                .margin = win.modal.margin,
                .padding = win.modal.padding,
                .gap = win.modal.gap,
                .scrim_alpha = win.modal.backdropAlpha(),
                .media = alertDialogMedia(win.alert_dialog.icon),
            },
            .wellbeing_widget = win.wellbeing_widget.toKitOption(),
        };
    }
};

/// Maps a configured alert-dialog icon choice onto `alert_dialog.Media`.
pub fn alertDialogMedia(icon: overlay_config.AlertDialog.Icon) alert_dialog.Media {
    return switch (icon) {
        .warning => .warning,
        .info => .info,
        .@"error" => .err,
        .none => .none,
    };
}

/// Applies the user's `[ui]` and overlay settings, from the next frame on.
pub fn configure(self: *KitOverlay, options: Options) void {
    const duration: u16 = @intCast(@min(options.ui.animation_duration_ms, @as(u32, std.math.maxInt(u16))));
    self.toasts.motion = options.ui.motion;
    self.toasts.duration_ms = duration;
    self.alert.motion = options.ui.motion;
    self.alert.duration_ms = duration;
    self.dialog.motion = options.ui.motion;
    self.dialog.duration_ms = duration;
    self.lock_screen.motion = options.ui.motion;
    self.lock_screen.duration_ms = duration;
    self.link_menu.motion = options.ui.motion;
    self.color_scheme = options.ui.color_scheme;
    self.focus_ring_width = options.ui.focus_ring_width;
    self.focus_ring_opacity = options.ui.focus_ring_opacity;
    self.tooltip_metrics = .{
        .pad_x = options.ui.tooltip_padding_x,
        .pad_y = options.ui.tooltip_padding_y,
        .gap = options.ui.tooltip_gap,
    };

    if (self.toasts.option.position != options.toast.position or
        self.toasts.option.layout != options.toast.layout)
    {
        self.table = .empty;
    }
    self.alert.option = options.banner;
    self.toasts.option = options.toast;
    self.dialog.option = options.dialog;
    _ = kit_widget.configure(&self.wellbeing_widget, options.wellbeing_widget);
}

/// Shows or updates the persistent alert banner. Returns whether a redraw is due.
pub fn showAlert(self: *KitOverlay, request: kit_alert.Request) bool {
    return kit_alert.update(&self.alert, .{ .show = request });
}

/// Dismisses the persistent alert banner. Returns whether a redraw is due.
pub fn dismissAlert(self: *KitOverlay) bool {
    return kit_alert.update(&self.alert, .dismiss);
}

pub fn alertShown(self: *const KitOverlay) bool {
    return self.alert.isShown();
}

/// Shows or updates the wellbeing lock screen. Returns whether a redraw is due.
pub fn syncLockScreen(self: *KitOverlay, request: kit_lock.Request) bool {
    const outcome = kit_lock.update(&self.lock_screen, .{ .sync = request });
    if (outcome != .redraw) return false;
    _ = toast.update(&self.toasts, .{ .pointer = .away });
    _ = kit_alert.update(&self.alert, .{ .pointer = .away });
    _ = kit_widget.update(&self.wellbeing_widget, .leave);
    return true;
}

pub fn closeLockScreen(self: *KitOverlay) bool {
    return kit_lock.update(&self.lock_screen, .close) == .redraw;
}

pub fn lockScreenInput(self: *KitOverlay, event: kit_lock.Event) kit_lock.Outcome {
    return kit_lock.update(&self.lock_screen, event);
}

pub fn lockScreenShown(self: *const KitOverlay) bool {
    return self.lock_screen.isShown();
}

pub fn lockScreenTakesInput(self: *const KitOverlay) bool {
    return self.lock_screen.acceptsInput();
}

/// Returns which part of the lock/reminder overlay lies at logical `(x, y)`.
pub fn lockScreenHit(self: *const KitOverlay, x: f32, y: f32) kit_lock.Hit {
    return self.lock_screen.hit(self.tree.hitTest(x, y));
}

/// Whether a modal scrim (lock screen or alert dialog) currently covers the window.
pub fn hasScrim(self: *const KitOverlay) bool {
    return self.lock_screen.isShown() or self.dialog.phase != .closed;
}

/// Shows a toast. Returns whether a redraw is due.
pub fn push(self: *KitOverlay, request: toast.Push) bool {
    return toast.update(&self.toasts, .{ .push = request });
}

/// Shows a toast and returns its assigned serial along with whether a redraw
/// is due, so callers can track or dismiss that specific entry later.
pub fn pushTracked(self: *KitOverlay, request: toast.Push) struct { changed: bool, serial: u32 } {
    const serial = self.toasts.next_serial;
    const changed = toast.update(&self.toasts, .{ .push = request });
    return .{ .changed = changed, .serial = serial };
}

/// Whether toast `serial` is still queued or visible and not yet leaving.
pub fn hasToast(self: *const KitOverlay, serial: u32) bool {
    for (self.toasts.entries[0..self.toasts.len]) |entry| {
        if (entry.serial == serial) return entry.phase != .leaving;
    }
    return false;
}

/// Dismisses toast `serial`. Returns whether a redraw is due.
pub fn dismissToast(self: *KitOverlay, serial: u32) bool {
    return toast.update(&self.toasts, .{ .dismiss = serial });
}

/// Asks `request` in the dialog. Returns whether a redraw is due.
/// A dialog that is already up keeps its own question.
pub fn openDialog(self: *KitOverlay, request: alert_dialog.Request) bool {
    if (alert_dialog.update(&self.dialog, .{ .open = request }) != .redraw) return false;
    // The scrim is between the pointer and the stack/banner now.
    _ = toast.update(&self.toasts, .{ .pointer = .away });
    _ = kit_alert.update(&self.alert, .{ .pointer = .away });
    _ = kit_widget.update(&self.wellbeing_widget, .leave);
    return true;
}

/// Toggles the floating wellbeing focus kit_widget. Returns whether a redraw is due.
pub fn toggleWellbeingWidget(self: *KitOverlay) bool {
    return kit_widget.update(&self.wellbeing_widget, .toggle_visible) != .quiet;
}

/// Hides the floating wellbeing focus kit_widget. Returns whether a redraw is due.
pub fn hideWellbeingWidget(self: *KitOverlay) bool {
    return kit_widget.update(&self.wellbeing_widget, .hide) != .quiet;
}

pub fn wellbeingWidgetShown(self: *const KitOverlay) bool {
    return self.wellbeing_widget.visible;
}

/// Updates the floating wellbeing widget's timer snapshot. Returns whether a redraw is due.
pub fn syncWellbeingWidget(self: *KitOverlay, snapshot: kit_widget.Snapshot) bool {
    return kit_widget.update(&self.wellbeing_widget, .{ .sync = snapshot }) != .quiet;
}

/// Applies `event` to the open alert dialog and returns what it did: on
/// `.chosen` the caller does what that action stands for.
pub fn dialogInput(self: *KitOverlay, event: alert_dialog.Event) alert_dialog.Outcome {
    return alert_dialog.update(&self.dialog, event);
}

/// Whether the dialog is up and taking keys and clicks. False from the
/// moment it starts to fade out: input is the terminal's again by then.
pub fn dialogTakesInput(self: *const KitOverlay) bool {
    return self.dialog.phase.acceptsInput();
}

/// Advances timers and motion by `dt_ms`. Returns whether a redraw is due.
/// While a modal scrim is up, toast lifetimes and non-scrim motion stand still.
pub fn tick(self: *KitOverlay, dt_ms: u64) bool {
    const dt = std.math.lossyCast(u32, dt_ms);
    const scrim_up = self.hasScrim();
    if (scrim_up) {
        self.elapsed_ms = 0;
        self.motion = .settled;
    } else {
        self.elapsed_ms = switch (self.motion) {
            .moving => self.elapsed_ms +| dt,
            .settled => 0,
        };
    }
    const toasts_changed = if (!scrim_up) toast.update(&self.toasts, .{ .tick = dt }) else false;
    const alert_changed = kit_alert.update(&self.alert, .{ .tick = dt });
    const dialog_changed = if (self.dialog.phase != .closed) alert_dialog.update(&self.dialog, .{ .tick = dt }) != .quiet else false;
    const lock_changed = if (self.lock_screen.isShown()) kit_lock.update(&self.lock_screen, .{ .tick = dt }) != .quiet else false;
    const menu_changed = switch (self.link_menu.phase) {
        .closed, .open => false,
        .copied => |*elapsed| blk: {
            if (self.link_menu.motion == .none) {
                self.link_menu.close();
            } else {
                const step: u16 = @intCast(@min(dt, std.math.maxInt(u16)));
                elapsed.* +|= step;
                if (elapsed.* >= copy_success_hold_ms) self.link_menu.close();
            }
            break :blk true;
        },
    };
    return menu_changed or dialog_changed or lock_changed or (!scrim_up and (toasts_changed or alert_changed or self.motion == .moving));
}

fn minWake(a: ?u32, b: ?u32) ?u32 {
    return if (a) |av| (if (b) |bv| @min(av, bv) else av) else b;
}

/// Milliseconds until `tick` has something to do, or null when only an
/// event can change what is shown.
pub fn wakeMs(self: *const KitOverlay) ?u32 {
    var best: ?u32 = self.lock_screen.wakeMs();
    best = minWake(best, self.dialog.phase.wakeMs());
    best = minWake(best, self.alert.wakeMs());
    if (!self.hasScrim()) {
        if (self.motion == .moving or self.link_menu.phase == .copied) {
            best = minWake(best, kit_motion.frame_ms);
        }
        best = minWake(best, self.toasts.wakeMs());
    }
    return best;
}

/// The pointer moved to `x`, `y` in logical pixels. Returns whether a
/// redraw is due. Toasts keep their time while it is over one of them.
pub fn pointerMoved(self: *KitOverlay, x: f32, y: f32) bool {
    const id = self.tree.hitTest(x, y);
    if (self.link_menu.isOpen()) {
        const over = id == link_menu_copy_id;
        if (over == self.link_menu.hover) return false;
        self.link_menu.hover = over;
        return true;
    }
    if (self.lock_screen.isShown()) {
        const over: kit_lock.Pointer = if (self.lock_screen.hit(id) == .unlock) .unlock else .away;
        return kit_lock.update(&self.lock_screen, .{ .pointer = over }) == .redraw;
    }
    if (self.dialog.phase != .closed) {
        const over: u8 = switch (alert_dialog.hit(id) orelse return false) {
            .action => |index| index,
            .scrim, .card => alert_dialog.no_action,
        };
        return alert_dialog.update(&self.dialog, .{ .pointer = over }) == .redraw;
    }
    if (self.wellbeing_widget.holdsPress()) {
        return kit_widget.update(&self.wellbeing_widget, .{ .pointer = .{
            .over = self.wellbeing_widget.hit(id),
            .x = x,
            .y = y,
        } }) != .quiet;
    }
    const widget_changed = kit_widget.update(&self.wellbeing_widget, .{ .pointer = .{
        .over = self.wellbeing_widget.hit(id),
        .x = x,
        .y = y,
    } }) != .quiet;
    const alert_over: kit_alert.Pointer = if (self.alert.hit(id) == .close) .close else .away;
    const alert_changed = kit_alert.update(&self.alert, .{ .pointer = alert_over });
    const over = self.toasts.hit(id) != .none;
    const toast_changed = toast.update(&self.toasts, .{ .pointer = if (over) .over else .away });
    return widget_changed or alert_changed or toast_changed;
}

/// The pointer left the window. Returns whether a redraw is due.
pub fn pointerLeft(self: *KitOverlay) bool {
    const toast_changed = toast.update(&self.toasts, .{ .pointer = .away });
    const widget_changed = kit_widget.update(&self.wellbeing_widget, .leave) != .quiet;
    const alert_changed = kit_alert.update(&self.alert, .{ .pointer = .away });
    const dialog_changed = alert_dialog.update(&self.dialog, .{ .pointer = alert_dialog.no_action }) == .redraw;
    const lock_changed = kit_lock.update(&self.lock_screen, .{ .pointer = .away }) == .redraw;
    return toast_changed or widget_changed or alert_changed or dialog_changed or lock_changed;
}

/// Returns the pointer shape requested by the kit surface at `(x, y)` in
/// logical pixels, or null when the pointer is over the terminal.
pub fn pointerShape(self: *const KitOverlay, x: f32, y: f32) ?Tree.PointerShape {
    if (self.tree.hit(x, y)) |node| return node.box.pointer;
    if (self.hasScrim()) return .arrow;
    return null;
}

pub const Press = union(enum) {
    /// Not on the kit's UI: the press belongs to the terminal.
    outside,
    /// Taken by the kit, nothing to redraw.
    taken,
    /// Taken by the kit, and a redraw is due.
    changed,
    /// On the scrim around the dialog. Nothing happened yet: the caller
    /// decides whether that dismisses it.
    scrim,
};

pub const LinkMenuAction = enum { copy };

pub const Release = union(enum) {
    quiet,
    redraw,
    dialog: alert_dialog.Outcome,
    lock_unlocked,
    wellbeing_widget: kit_widget.Action,
    link_menu: LinkMenuAction,
};

/// Whether the link context menu is open. The caller suppresses hover and
/// terminal link activation while it is.
pub fn linkMenuOpen(self: *const KitOverlay) bool {
    return self.link_menu.isOpen();
}

/// Opens the link context menu at `(x, y)` in logical pixels.
pub fn openLinkMenu(self: *KitOverlay, uri: []const u8, x: f32, y: f32) void {
    self.link_menu.show(uri, x, y);
}

/// The URI held by the menu, valid until the next frame is built. Read before
/// acting on a menu release, which closes it.
pub fn linkMenuUri(self: *const KitOverlay) []const u8 {
    return self.link_menu.uri[0..self.link_menu.len];
}

/// The left button went down at `x`, `y` in logical pixels. Buttons only look
/// pressed from here on; `release` is what takes them.
pub fn press(self: *KitOverlay, x: f32, y: f32) Press {
    const id = self.tree.hitTest(x, y);
    if (self.link_menu.isOpen()) {
        if (id == link_menu_copy_id) return .taken;
        if (id != link_menu_layer_id) return .taken;
        self.link_menu.close();
        return .changed;
    }
    if (self.lock_screen.isShown()) {
        return switch (self.lock_screen.hit(id)) {
            .unlock => if (kit_lock.update(&self.lock_screen, .press) == .redraw) .changed else .taken,
            .scrim, .card, .none => if (kit_lock.update(&self.lock_screen, .blur) == .redraw) .changed else .taken,
        };
    }
    if (self.dialog.phase != .closed) {
        return switch (alert_dialog.hit(id) orelse return .taken) {
            .action => |index| if (alert_dialog.update(&self.dialog, .{ .press = index }) == .redraw) .changed else .taken,
            .scrim => .scrim,
            .card => if (alert_dialog.update(&self.dialog, .blur) == .redraw) .changed else .taken,
        };
    }
    switch (self.alert.hit(id)) {
        .close => return if (kit_alert.update(&self.alert, .press)) .changed else .taken,
        .card => return .taken,
        .none => {},
    }
    switch (self.toasts.hit(id)) {
        .none, .stack => {},
        .toast => return .taken,
        .close => |serial| return if (toast.update(&self.toasts, .{ .dismiss = serial })) .changed else .taken,
    }
    const widget_hit = self.wellbeing_widget.hit(id);
    if (widget_hit == .none) return .outside;
    return switch (kit_widget.update(&self.wellbeing_widget, .{ .press = .{ .hit = widget_hit, .x = x, .y = y } })) {
        .quiet => .taken,
        .redraw, .action => .changed,
    };
}

/// Whether the pointer is held by a kit surface and its release belongs to
/// the kit, wherever the pointer is. The link menu counts even before a press
/// because its layer and copy item need the same release path.
pub fn holdsPress(self: *const KitOverlay) bool {
    return self.link_menu.isOpen() or
        self.lock_screen.touch == .pressed or
        self.dialog.pressed != alert_dialog.no_action or
        self.alert.touch == .pressed or
        self.wellbeing_widget.holdsPress();
}

/// The left button was let go after a press the kit holds at `(x, y)`.
pub fn release(self: *KitOverlay, x: f32, y: f32) Release {
    if (self.link_menu.isOpen()) {
        if (self.tree.hitTest(x, y) == link_menu_copy_id) {
            self.link_menu.markCopied();
            return .{ .link_menu = .copy };
        }
        return .quiet;
    }
    if (self.lock_screen.touch == .pressed) {
        const id = self.tree.hitTest(x, y);
        const over: kit_lock.Pointer = if (self.lock_screen.hit(id) == .unlock) .unlock else .away;
        return switch (kit_lock.update(&self.lock_screen, .{ .release = over })) {
            .quiet => .quiet,
            .redraw => .redraw,
            .unlocked => .lock_unlocked,
        };
    }
    if (self.alert.touch == .pressed) {
        const id = self.tree.hitTest(x, y);
        const over: kit_alert.Pointer = if (self.alert.hit(id) == .close) .close else .away;
        return if (kit_alert.update(&self.alert, .{ .release = over })) .redraw else .quiet;
    }
    if (self.dialog.pressed != alert_dialog.no_action) {
        return .{ .dialog = alert_dialog.update(&self.dialog, .release) };
    }
    if (self.wellbeing_widget.holdsPress()) {
        const over = self.wellbeing_widget.hit(self.tree.hitTest(x, y));
        return switch (kit_widget.update(&self.wellbeing_widget, .{ .release = over })) {
            .quiet => .quiet,
            .redraw => .redraw,
            .action => |act| .{ .wellbeing_widget = act },
        };
    }
    return .quiet;
}

/// Dismisses the oldest toast that is not already leaving. Returns whether
/// there was one, which is also when a redraw is due.
pub fn dismissOldest(self: *KitOverlay) bool {
    for (self.toasts.visible()) |entry| {
        if (entry.phase == .leaving) continue;
        return toast.update(&self.toasts, .{ .dismiss = entry.serial });
    }
    return false;
}

/// Returns whether a redraw is due.
pub fn dismissAll(self: *KitOverlay) bool {
    return toast.update(&self.toasts, .dismiss_all);
}

/// The display scale changed, or the atlas was cleared (pass the current
/// scale): glyphs are rasterized again at `scale` on their next use.
pub fn glyphsLost(self: *KitOverlay, scale: f32) void {
    self.painter.clearGlyphs();
    self.font.setScale(scale) catch |err| {
        log.err("cannot size the UI font for scale {d:.2}: {t}", .{ scale, err });
    };
}

/// Builds this frame's UI for a window of `width` by `height` logical
/// pixels over a terminal whose background is `background` (sRGB).
/// Returns whether the window has to be drawn for the kit's sake: there
/// is UI to draw, or the last frame's to take away.
pub fn buildFrame(self: *KitOverlay, atlas: *Atlas, width: f32, height: f32, background: [3]u8, link_hint: ?LinkHint) bool {
    const dt_ms = self.elapsed_ms;
    self.elapsed_ms = 0;
    const drawn_before = self.painter.len > 0;
    self.painter.begin();
    self.tree.reset();
    var themed = self.color_scheme.variant(background).theme().*;
    themed.ring_width = self.focus_ring_width;
    themed.ring_opacity = self.focus_ring_opacity;
    self.build(atlas, width, height, &themed, dt_ms, link_hint) catch |err| {
        // The same state would fail the same way every frame.
        if (self.lock_screen.isShown()) {
            log.err("cannot show the lock screen, dropping it: {t}", .{err});
            self.lock_screen = .empty;
        } else if (self.dialog.phase != .closed) {
            log.err("cannot show the dialog, dropping it: {t}", .{err});
            self.dialog = .empty;
        } else {
            log.err("cannot show overlays ({d} toasts), dropping them: {t}", .{ self.toasts.len, err });
            self.alert = .empty;
            self.toasts = .empty;
            self.wellbeing_widget.visible = false;
        }
        _ = self.skipFrame();
    };
    return drawn_before or self.painter.len > 0;
}

fn build(self: *KitOverlay, atlas: *Atlas, width: f32, height: f32, theme: *const Theme, dt_ms: u32, link_hint: ?LinkHint) !void {
    if (self.lock_screen.isShown()) {
        try kit_lock.viewIn(&self.lock_screen, &self.tree, theme, width);
        try self.tree.layout(self.font.measurer(), width, height);
        self.motion = .settled;
        try self.painter.paint(&self.tree, &self.font, atlas);
        return;
    }
    if (self.dialog.phase != .closed) {
        // The scrim covers the window, so non-modal surfaces are not built.
        _ = try alert_dialog.viewIn(&self.dialog, &self.tree, theme, width);
        try self.tree.layout(self.font.measurer(), width, height);
        self.motion = .settled;
        try self.painter.paint(&self.tree, &self.font, atlas);
        return;
    }
    const chrome_h = kit_titlebar.effectiveHeight(self.titlebar.mode, self.titlebar.state, self.titlebar.insets);
    if (chrome_h > 0) {
        _ = try kit_titlebar.view(&self.tree, theme, .{
            .title = self.titlebar.titleSlice(),
            .width = width,
            .state = self.titlebar.state,
            .capabilities = self.titlebar.capabilities,
            .insets = self.titlebar.insets,
            .hovered = self.titlebar.hovered,
            .pressed = self.titlebar.pressed,
        });
    }
    const widget_root = try kit_widget.view(&self.wellbeing_widget, &self.tree, theme, width, height);
    const banner = try kit_alert.view(&self.alert, &self.tree, theme);
    const stack = try toast.view(&self.toasts, &self.tree, theme);
    const widget_tip = try kit_widget.viewTooltip(&self.wellbeing_widget, &self.tree, theme, width, height, self.tooltip_metrics);
    if (self.link_menu.isOpen()) {
        try self.viewLinkMenu(theme);
    } else if (link_hint) |hint| _ = try self.viewLinkHint(theme, width, hint);
    try self.tree.layout(self.font.measurer(), width, height);
    kit_widget.place(&self.wellbeing_widget, &self.tree, widget_root, width, height);
    kit_widget.placeTooltip(&self.tree, widget_root, widget_tip, width, height);
    kit_alert.place(&self.alert, &self.tree, banner);
    self.motion = try toast.place(&self.toasts, &self.tree, stack, &self.table, dt_ms);
    if (chrome_h > 0) {
        for ([_]?Tree.Index{ widget_root, widget_tip, banner, stack }) |root| {
            if (root) |index| self.tree.translate(index, 0, chrome_h);
        }
    }
    try self.painter.paint(&self.tree, &self.font, atlas);
}

/// Start of the last `n` bytes, moved forward to a UTF-8 boundary.
fn tailStart(bytes: []const u8, n: usize) usize {
    if (bytes.len <= n) return 0;
    var start = bytes.len - n;
    while (start < bytes.len and bytes[start] & 0xC0 == 0x80) start += 1;
    return start;
}

/// Lays the URI out for the tooltip. `multiline` wraps at codepoint
/// boundaries into short lines; `head_tail` keeps both ends of a long URI;
/// `wide` uses the URI itself and the text node truncates it.
fn linkHintText(self: *KitOverlay, uri: []const u8, style: hyperlink.TargetStyle, layout: hyperlink.TooltipLayout) []const u8 {
    const buf = &self.link_hint_text;
    if (style == .head_tail) {
        const head_chars = @min(@as(usize, layout.head_bytes), link_hint_max_line_bytes);
        const tail_chars = @min(@as(usize, layout.tail_bytes), link_hint_max_line_bytes);
        if (uri.len <= head_chars + tail_chars) return uri;
        const head = text.cut(uri, head_chars);
        const tail = uri[tailStart(uri, tail_chars)..];
        const ell = text.ellipsis_bytes;
        @memcpy(buf[0..head], uri[0..head]);
        @memcpy(buf[head..][0..ell.len], ell);
        @memcpy(buf[head + ell.len ..][0..tail.len], tail);
        return buf[0 .. head + ell.len + tail.len];
    }
    var len: usize = 0;
    var src: usize = 0;
    var line: usize = 0;
    const max_lines = @min(@as(usize, layout.max_lines), link_hint_max_lines);
    while (line < max_lines and src < uri.len) : (line += 1) {
        if (line != 0) {
            buf[len] = '\n';
            len += 1;
        }
        const room = @min(@as(usize, layout.line_bytes), @min(link_hint_max_line_bytes, buf.len - len - text.ellipsis_bytes.len));
        const n = text.cut(uri[src..], room);
        if (n == 0) break;
        @memcpy(buf[len..][0..n], uri[src..][0..n]);
        len += n;
        src += n;
    }
    if (src < uri.len) {
        @memcpy(buf[len..][0..text.ellipsis_bytes.len], text.ellipsis_bytes);
        len += text.ellipsis_bytes.len;
    }
    return buf[0..len];
}

/// Writes a narrow card with the target URI next to the pointer. The card has
/// no id, so it never takes a click from the link underneath.
fn viewLinkHint(self: *KitOverlay, theme: *const Theme, width: f32, hint: LinkHint) Tree.Error!void {
    const card = try tooltip.openAt(&self.tree, theme, hint.x, hint.y, self.tooltip_metrics);
    const wide = hint.style == .wide;
    const cap: f32 = @floatFromInt(if (wide) hint.layout.wide_width else hint.layout.width);
    const max_width = @max(@as(f32, 1), @min(cap, width - 16));
    const bytes = if (wide) hint.uri else self.linkHintText(hint.uri, hint.style, hint.layout);
    _ = try self.tree.text(bytes, .{
        .color = theme.foreground,
        .style = .xs,
        .wrap = if (wide) .ellipsis else .none,
        .width = .{ .fit_at_most = max_width },
    });
    tooltip.close(&self.tree, card);
}

const link_menu_layer_id = Tree.Id.of("link_menu_layer");
const link_menu_card_id = Tree.Id.of("link_menu_card");
const link_menu_copy_id = Tree.Id.of("link_menu_copy");

/// The link context menu: a transparent layer, a card at the pointer and the
/// copy action. The target stays in the hover tooltip; the menu does not
/// repeat it. The layer and card take pointer hits while the menu is open.
fn viewLinkMenu(self: *KitOverlay, theme: *const Theme) !void {
    const menu = &self.link_menu;
    _ = try self.tree.leaf(.{ .id = link_menu_layer_id, .width = .fill, .height = .fill });
    const card = try self.tree.open(.{
        .id = link_menu_card_id,
        .padding = .all(popup.padding),
        .fill = theme.popover,
        .border = theme.border,
        .border_width = Theme.border_width,
        .radius = Theme.radius_md,
    });
    try self.tree.anchorAt(card, menu.x, menu.y);
    const copied = menu.phase == .copied;
    const row = try self.tree.open(.{
        .id = link_menu_copy_id,
        .pointer = .hand,
        .axis = .row,
        .width = .fill,
        .height = .{ .fixed = popup.item_height },
        .padding = .symmetric(8, 0),
        .gap = 8,
        .cross = .center,
        .fill = if (menu.hover) theme.accent else .transparent,
        .radius = Theme.radius_sm,
    });
    _ = try self.tree.text(if (copied) "Copied" else "Copy Hyperlink", .{
        .color = theme.foreground,
        .width = .fill,
        .wrap = .ellipsis,
    });
    _ = try self.tree.icon(.{
        .codepoint = if (copied) icons.check else icons.copy,
        .color = if (copied) theme.success else theme.muted_foreground,
        .size = Theme.icon,
    });
    self.tree.close(row);
    self.tree.close(card);
}

/// A frame in which the kit's UI is hidden: nothing is drawn and nothing
/// can be hit. Returns whether the last frame's UI has to be taken away.
pub fn skipFrame(self: *KitOverlay) bool {
    const drawn_before = self.painter.len > 0;
    self.painter.begin();
    self.tree.reset();
    self.motion = .settled;
    return drawn_before;
}

/// Draws what `buildFrame` built into the bound framebuffer of `width` by
/// `height` physical pixels.
pub fn draw(self: *const KitOverlay, atlas: *const Atlas, width: f32, height: f32) void {
    self.painter.draw(atlas, width, height);
}
