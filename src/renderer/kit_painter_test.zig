//! Renders the UI kit's toast stack, banner and dialog offscreen with the
//! real font and checks the pixels. With `-Dkit-shots=<dir>` the frames are
//! also saved there as PPM files, to judge the look by eye.

const std = @import("std");
const testing = std.testing;

const gl = @import("gl.zig");
const Atlas = @import("Atlas.zig");
const KitPainter = @import("KitPainter.zig");
const testGlContext = @import("../platform/root.zig").testGlContext;
const KitFont = @import("../freetype/KitFont.zig");
const Theme = @import("../kit/Theme.zig");
const Color = Theme.Color;
const text = @import("../kit/text.zig");
const icons = @import("../kit/icons.zig");
const Tree = @import("../kit/Tree.zig");
const layout = @import("../kit/layout.zig");
const memory = @import("../kit/memory.zig");
const badge = @import("../kit/badge.zig");
const button = @import("../kit/button.zig");
const kbd = @import("../kit/kbd.zig");
const alert = @import("../kit/alert.zig");
const alert_dialog = @import("../kit/alert_dialog.zig");
const lock_screen = @import("../kit/lock_screen.zig");
const toast_stack = @import("../kit/toast.zig");
const separator = @import("../kit/separator.zig");
const tabs = @import("../kit/tabs.zig");
const checkbox = @import("../kit/checkbox.zig");
const switch_control = @import("../kit/switch.zig");
const slider = @import("../kit/slider.zig");
const input = @import("../kit/input.zig");
const card = @import("../kit/card.zig");
const callout = @import("../kit/callout.zig");
const collapsible = @import("../kit/collapsible.zig");
const field = @import("../kit/field.zig");
const scroll_area = @import("../kit/scroll_area.zig");
const button_group = @import("../kit/button_group.zig");
const input_group = @import("../kit/input_group.zig");
const chart = @import("../kit/chart.zig");

const inter: KitFont.Files = .{
    .regular = "assets/fonts/Inter-Regular.ttf",
    .medium = "assets/fonts/Inter-Medium.ttf",
    .semibold = "assets/fonts/Inter-SemiBold.ttf",
};

/// Logical size of the test window.
const view_width = 760;
const view_height = 440;

const terminal_dark: Color = .rgb(0x101014);
const terminal_light: Color = .rgb(0xfbfaf7);

const Scene = enum {
    /// Hand-built banner and toasts, as approved in the token preview.
    overlay,
    /// The confirm dialog (`kit/alert_dialog.zig`), fully in.
    dialog,
    /// The same dialog after one Tab: the ring is on Cancel.
    dialog_cancel_focused,
    /// The same dialog with a media icon above its title.
    dialog_media,
    /// The app's toast stack (`kit/toast.zig`), expanded, its newest toast halfway in.
    toasts,
    /// The app's toast stack (`kit/toast.zig`), settled in the default stacked deck layout.
    toasts_stacked,
    /// Every shared component in every variant, size and state.
    specimen,
    /// Persistent top-center alert banner (`kit/alert.zig`).
    alert,
    /// Wellbeing lock screen (`kit/lock_screen.zig`).
    lock_screen,
    /// A clipping box with a larger box and a long text inside it.
    clip,
};

const clip_text = "A line far longer than the box that holds it";

const Marks = struct {
    toast: Tree.Index = Tree.none,
    title: Tree.Index = Tree.none,
    dialog: Tree.Index = Tree.none,
    confirm: Tree.Index = Tree.none,
    cancel: Tree.Index = Tree.none,
    alert_card: Tree.Index = Tree.none,
    alert_close: Tree.Index = Tree.none,
    lock_card: Tree.Index = Tree.none,
    lock_unlock: Tree.Index = Tree.none,
    /// The clipping box of the `clip` scene.
    clip: Tree.Index = Tree.none,
    /// Shared components in the specimen scene.
    separator: Tree.Index = Tree.none,
    tabs: Tree.Index = Tree.none,
    tabs_line: Tree.Index = Tree.none,
    checkbox: Tree.Index = Tree.none,
    switch_control: Tree.Index = Tree.none,
    slider: Tree.Index = Tree.none,
    input: Tree.Index = Tree.none,
    callout: Tree.Index = Tree.none,
    card: Tree.Index = Tree.none,
    collapsible: Tree.Index = Tree.none,
    field: Tree.Index = Tree.none,
    scroll_area: Tree.Index = Tree.none,
    button_group: Tree.Index = Tree.none,
    input_group: Tree.Index = Tree.none,
};

fn toast(tree: *Tree, theme: *const Theme, icon: Color, title: []const u8, description: []const u8, marks: ?*Marks) !void {
    const box = try tree.open(.{
        .axis = .row,
        .width = .{ .fixed = 356 },
        .padding = .symmetric(16, 14),
        .gap = 10,
        .fill = theme.popover,
        .border = theme.border,
        .border_width = Theme.border_width,
        .radius = Theme.radius,
    });
    const dot = try tree.open(.{ .padding = .{ .top = 2 } });
    _ = try tree.icon(.{ .codepoint = icons.info, .color = icon, .size = Theme.icon });
    tree.close(dot);
    const body = try tree.open(.{ .width = .fill });
    const title_node = try tree.text(title, .{ .color = theme.foreground, .style = .sm_medium });
    _ = try tree.text(description, .{ .color = theme.muted_foreground, .width = .fill });
    tree.close(body);
    tree.close(box);
    if (marks) |m| {
        m.toast = box;
        m.title = title_node;
    }
}

fn build(
    tree: *Tree,
    scene: Scene,
    theme: *const Theme,
    toasts: *const toast_stack.State,
    dialog_state: *const alert_dialog.State,
    alert_state: *const alert.State,
    lock_state: *const lock_screen.State,
) !Marks {
    var marks: Marks = .{};
    switch (scene) {
        .overlay => {
            const banner = try tree.open(.{
                .axis = .row,
                .width = .fill,
                .padding = .symmetric(16, 10),
                .gap = 10,
                .cross = .center,
                .fill = theme.popover,
                .border = theme.border,
                .border_width = Theme.border_width,
            });
            _ = try tree.leaf(.{ .width = .{ .fixed = 8 }, .height = .{ .fixed = 8 }, .radius = 4, .fill = theme.destructive });
            _ = try tree.text("Config not reloaded.", .{ .color = theme.foreground, .style = .sm_medium });
            _ = try tree.text("Unknown key \u{201C}font.sizee\u{201D} on line 14.", .{ .color = theme.muted_foreground });
            tree.close(banner);

            const stack = try tree.open(.{ .width = .fill, .height = .fill, .main = .end, .cross = .end, .padding = .all(24), .gap = 14 });
            try toast(tree, theme, theme.info, "Focus session started", "25 minutes. Press Ctrl Shift P to pause, or keep typing to dismiss this.", null);
            try toast(tree, theme, theme.success, "Copied 3 lines", "Selection is on the clipboard.", &marks);
            tree.close(stack);
        },
        .dialog, .dialog_cancel_focused, .dialog_media => {
            _ = try alert_dialog.view(dialog_state, tree, theme) orelse unreachable;
            marks.dialog = nodeWithId(tree, alert_dialog.card_id);
            // A button's id is on its ring slot; the face is the slot's
            // only child.
            marks.cancel = nodeWithId(tree, alert_dialog.actionId(0)) + 1;
            marks.confirm = nodeWithId(tree, alert_dialog.actionId(1)) + 1;
        },
        .toasts, .toasts_stacked => _ = try toast_stack.view(toasts, tree, theme),
        .specimen => try specimen(tree, theme, &marks),
        .alert => {
            _ = try alert.view(alert_state, tree, theme) orelse unreachable;
            marks.alert_card = nodeWithId(tree, alert.card_id);
            marks.alert_close = nodeWithId(tree, alert.close_id) + 1;
        },
        .lock_screen => {
            try lock_screen.view(lock_state, tree, theme);
            marks.lock_card = nodeWithId(tree, lock_screen.card_id);
            marks.lock_unlock = nodeWithId(tree, lock_screen.unlock_id) + 1;
        },
        .clip => {
            const page = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(40) });
            marks.clip = try tree.open(.{
                .width = .{ .fixed = 100 },
                .height = .{ .fixed = 60 },
                .overflow = .clip,
            });
            _ = try tree.leaf(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 30 }, .fill = theme.destructive });
            _ = try tree.text(clip_text, .{ .color = theme.foreground });
            _ = try tree.leaf(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 300 }, .fill = theme.info });
            tree.close(marks.clip);
            tree.close(page);
        },
    }
    return marks;
}

/// One row per button variant with its states left to right (normal,
/// hovered, pressed, focused, disabled), the sizes and key caps on the left;
/// the remaining shared components on the right.
fn specimen(tree: *Tree, theme: *const Theme, marks: *Marks) !void {
    const Row = struct { name: []const u8, variant: button.Variant, label: []const u8 };
    const rows = [_]Row{
        .{ .name = "Primary", .variant = .primary, .label = "Save" },
        .{ .name = "Outline", .variant = .outline, .label = "Cancel" },
        .{ .name = "Ghost", .variant = .ghost, .label = "Skip" },
        .{ .name = "Destructive", .variant = .destructive, .label = "Delete" },
        .{ .name = "Secondary", .variant = .secondary, .label = "Save" },
        .{ .name = "Link", .variant = .link, .label = "More" },
    };
    const name_width = 96;
    const sheet = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 10, .fill = theme.background });
    const columns = try tree.open(.{ .axis = .row, .width = .fill, .height = .fill, .gap = 20 });
    // The button rows need about 460 px; an explicit width keeps them from
    // overlapping the component column when both use `.fill`.
    const left = try tree.open(.{ .axis = .column, .width = .{ .fixed = 460 }, .gap = 8 });
    for (rows, 0..) |row, at| {
        const line = try tree.open(.{ .axis = .row, .gap = button.gap, .cross = .center });
        _ = try tree.text(row.name, .{ .color = theme.muted_foreground, .style = .xs, .width = .{ .fixed = name_width } });
        const first = tree.len;
        const id = Tree.Id.of("specimen.button").item(@intCast(at));
        try button.view(tree, theme, .{ .id = id, .label = row.label, .variant = row.variant });
        try button.view(tree, theme, .{ .id = id, .label = row.label, .variant = row.variant, .state = .hovered });
        try button.view(tree, theme, .{ .id = id, .label = row.label, .variant = row.variant, .state = .pressed });
        try button.view(tree, theme, .{ .id = id, .label = row.label, .variant = row.variant, .focused = true });
        try button.view(tree, theme, .{ .id = id, .label = row.label, .variant = row.variant, .state = .disabled });
        tree.close(line);
        if (row.variant == .primary) {
            // Faces of the normal and the disabled button: a slot holds a
            // face and a label, three nodes a button.
            marks.confirm = first + 1;
            marks.cancel = first + 4 * 3 + 1;
        }
    }
    const small = try tree.open(.{ .axis = .row, .gap = button.gap, .cross = .center });
    _ = try tree.text("Small", .{ .color = theme.muted_foreground, .style = .xs, .width = .{ .fixed = name_width } });
    for (rows) |row| {
        try button.view(tree, theme, .{ .id = Tree.Id.of("specimen.small"), .label = row.label, .variant = row.variant, .size = .sm });
    }
    try button.view(tree, theme, .{ .id = Tree.Id.of("specimen.xs"), .label = "Go", .size = .xs });
    try button.view(tree, theme, .{ .id = Tree.Id.of("specimen.icon"), .label = "", .icon = icons.settings, .variant = .ghost, .size = .sm });
    tree.close(small);
    const caps = try tree.open(.{ .axis = .row, .gap = 16, .cross = .center });
    _ = try tree.text("Kbd", .{ .color = theme.muted_foreground, .style = .xs, .width = .{ .fixed = name_width - 8 } });
    try kbd.view(tree, theme, "Esc", 1);
    try kbd.group(tree, theme, &.{ "Ctrl", "Shift", "P" }, 1);
    try button.view(tree, theme, .{ .id = Tree.Id.of("specimen.cap"), .label = "Cancel", .key_cap = "Esc" });
    tree.close(caps);
    const badges = try tree.open(.{ .axis = .row, .gap = 8, .cross = .center });
    _ = try tree.text("Badge", .{ .color = theme.muted_foreground, .style = .xs, .width = .{ .fixed = name_width } });
    try badge.view(tree, theme, .{ .label = "Default", .variant = .default });
    try badge.view(tree, theme, .{ .label = "Secondary", .variant = .secondary });
    try badge.view(tree, theme, .{ .label = "Muted", .variant = .muted });
    try badge.view(tree, theme, .{ .label = "Outline", .variant = .outline });
    try badge.view(tree, theme, .{ .label = "Destructive", .variant = .destructive });
    try badge.view(tree, theme, .{ .label = "Focus", .variant = .info });
    try badge.view(tree, theme, .{ .label = "Break", .variant = .success });
    try badge.view(tree, theme, .{ .label = "Warn", .variant = .warning });
    tree.close(badges);
    tree.close(left);

    const right = try tree.open(.{ .axis = .column, .width = .fill, .gap = 8 });
    const sep_id = Tree.Id.of("specimen.separator");
    try separator.view(tree, theme, .{ .id = sep_id });
    marks.separator = nodeWithId(tree, sep_id);

    const tab_ids = [_]Tree.Id{ Tree.Id.of("specimen.tab0"), Tree.Id.of("specimen.tab1") };
    const tabs_raised = [_]tabs.Tab{
        .{ .id = tab_ids[0], .label = "Today" },
        .{ .id = tab_ids[1], .label = "Focus" },
    };
    try tabs.view(tree, theme, .{ .tabs = &tabs_raised, .current = 0, .horizontal_width = .fill });
    marks.tabs = nodeWithId(tree, tab_ids[0]);

    const line_ids = [_]Tree.Id{ Tree.Id.of("specimen.line0"), Tree.Id.of("specimen.line1") };
    const tabs_line = [_]tabs.Tab{
        .{ .id = line_ids[0], .label = "Today" },
        .{ .id = line_ids[1], .label = "Focus" },
    };
    try tabs.view(tree, theme, .{ .tabs = &tabs_line, .current = 0, .variant = .line, .horizontal_width = .fill });
    marks.tabs_line = nodeWithId(tree, line_ids[0]);

    const checkbox_id = Tree.Id.of("specimen.checkbox");
    try checkbox.view(tree, theme, .{ .id = checkbox_id, .checked = true, .label = "Checked" });
    marks.checkbox = nodeWithId(tree, checkbox_id);

    const switch_id = Tree.Id.of("specimen.switch");
    try switch_control.view(tree, theme, .{ .id = switch_id, .checked = true });
    marks.switch_control = nodeWithId(tree, switch_id);

    const slider_id = Tree.Id.of("specimen.slider");
    try slider.view(tree, theme, .{ .id = slider_id, .value = 0.6, .value_label = "60%" });
    marks.slider = nodeWithId(tree, slider_id);

    const input_id = Tree.Id.of("specimen.input");
    try input.view(tree, theme, .{ .id = input_id, .value = "value", .placeholder = "placeholder" });
    marks.input = nodeWithId(tree, input_id);

    const callout_id = Tree.Id.of("specimen.callout");
    const callout_frame = try callout.view(tree, theme, .{ .id = callout_id, .variant = .destructive });
    try callout.title(tree, theme, callout_frame, "Config error");
    try callout.description(tree, theme, callout_frame, "the file could not be written");
    callout.close(tree, callout_frame);
    marks.callout = nodeWithId(tree, callout_id);

    const card_id = Tree.Id.of("specimen.card");
    const card_box = try card.open(tree, theme, .{ .id = card_id, .padding = .all(8), .gap = 4 });
    _ = try tree.text("Card", .{ .color = theme.foreground, .style = .sm });
    card.close(tree, card_box);
    marks.card = nodeWithId(tree, card_id);

    const collapsible_id = Tree.Id.of("specimen.collapsible");
    const collapsible_box = try collapsible.open(tree, theme, .{ .id = collapsible_id });
    const trigger = try collapsible.openTrigger(tree, theme, .{
        .id = Tree.Id.of("specimen.collapsible.trigger"),
        .title = "Details",
        .open = true,
    });
    try collapsible.closeTrigger(tree, theme, trigger);
    const collapsible_body = try collapsible.openContent(tree, theme, .{});
    _ = try tree.text("Body", .{ .color = theme.foreground, .style = .xs });
    collapsible.closeContent(tree, collapsible_body);
    collapsible.close(tree, collapsible_box);
    marks.collapsible = nodeWithId(tree, collapsible_id);

    const field_id = Tree.Id.of("specimen.field");
    const field_frame = try field.open(tree, theme, .{
        .id = field_id,
        .label = "Label",
        .description = "Description",
    });
    try field.close(tree, theme, field_frame);
    marks.field = nodeWithId(tree, field_id);

    const scroll_id = Tree.Id.of("specimen.scroll");
    const scroll_box = try scroll_area.open(tree, .{
        .id = scroll_id,
        .height = .{ .fixed = 48 },
    });
    _ = try tree.text("Scrolled", .{ .color = theme.foreground, .style = .xs });
    try scroll_area.close(tree, theme, scroll_box);
    marks.scroll_area = nodeWithId(tree, scroll_id);

    const group_id = Tree.Id.of("specimen.buttons");
    const group_frame = try button_group.open(tree, theme, .{ .id = group_id, .width = .fill });
    const segment = try button_group.openSegment(tree, theme, .{ .selected = true });
    _ = try tree.text("One", .{ .color = theme.foreground, .style = .xs });
    button_group.closeSegment(tree, segment);
    button_group.close(tree, group_frame);
    marks.button_group = nodeWithId(tree, group_id);

    const input_group_id = Tree.Id.of("specimen.input-group");
    const ig_frame = try input_group.open(tree, theme, .{ .id = input_group_id });
    const addon = try input_group.openAddon(tree, theme, .{});
    _ = try tree.text("@", .{ .color = theme.foreground, .style = .xs });
    input_group.closeAddon(tree, addon);
    input_group.close(tree, ig_frame);
    marks.input_group = nodeWithId(tree, input_group_id);

    tree.close(right);

    tree.close(columns);
    tree.close(sheet);
}

const Frame = struct {
    width: u32,
    height: u32,
    /// RGBA rows, top row first.
    pixels: []u8,
    scale: f32,

    fn deinit(self: *Frame) void {
        testing.allocator.free(self.pixels);
    }

    /// The pixel under a point given in logical pixels.
    fn at(self: *const Frame, x: f32, y: f32) [3]u8 {
        const px: u32 = @intFromFloat(@floor(x * self.scale));
        const py: u32 = @intFromFloat(@floor(y * self.scale));
        const offset = (py * self.width + px) * 4;
        return self.pixels[offset..][0..3].*;
    }

    /// How many pixels of a logical rectangle differ from `color`.
    fn countNot(self: *const Frame, rect: Tree.Rect, color: [3]u8) u32 {
        const area = layout.snap(rect, self.scale);
        var count: u32 = 0;
        var y = area.y;
        while (y < area.y + area.h) : (y += 1) {
            var x = area.x;
            while (x < area.x + area.w) : (x += 1) {
                const offset: usize = (@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))) * 4;
                if (!std.mem.eql(u8, self.pixels[offset..][0..3], &color)) count += 1;
            }
        }
        return count;
    }

    fn save(self: *const Frame, name: []const u8) !void {
        const dir = @import("test_options").kit_shots;
        if (dir.len == 0) return;
        const gpa = testing.allocator;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.ppm", .{ dir, name });
        defer gpa.free(path);
        var header_buffer: [32]u8 = undefined;
        const header = try std.fmt.bufPrint(&header_buffer, "P6\n{d} {d}\n255\n", .{ self.width, self.height });
        const data = try gpa.alloc(u8, header.len + @as(usize, self.width) * self.height * 3);
        defer gpa.free(data);
        @memcpy(data[0..header.len], header);
        var out: usize = header.len;
        var in: usize = 0;
        while (in < self.pixels.len) : (in += 4) {
            @memcpy(data[out..][0..3], self.pixels[in..][0..3]);
            out += 3;
        }
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = data });
    }
};

const Rendered = struct {
    frame: Frame,
    tree_nodes: [256]Tree.Node,
    tree_len: Tree.Index,
    marks: Marks,
    instances: u32,
    /// The texts of the `toasts` scene live here.
    toasts: toast_stack.State,
    /// The texts of the `dialog` scene live here.
    dialog: alert_dialog.State,
    /// The texts of the `alert` scene live here.
    alert: alert.State,
    /// The texts of the `lock_screen` scene live here.
    lock_screen: lock_screen.State,

    fn card(self: *const Rendered, serial: u32) Tree.Rect {
        for (self.tree_nodes[0..self.tree_len]) |node| {
            if (node.box.id == toast_stack.cardId(serial)) return node.rect;
        }
        unreachable; // the scene shows every toast it pushed
    }

    fn rect(self: *const Rendered, index: Tree.Index) Tree.Rect {
        return self.tree_nodes[index].rect;
    }
};

fn nodeWithId(tree: *const Tree, id: Tree.Id) Tree.Index {
    for (tree.nodes[0..tree.len], 0..) |node, index| {
        if (node.box.id == id) return @intCast(index);
    }
    unreachable;
}

fn rgb(color: Color) [3]u8 {
    return .{ color.r, color.g, color.b };
}

/// Lays `scene` out and draws it over `background` into an offscreen
/// framebuffer at `scale`.
fn render(scene: Scene, variant: Theme.Variant, background: Color, scale: f32, kerning: KitFont.Kerning) !Rendered {
    try testGlContext();
    const gpa = testing.allocator;

    var atlas = try Atlas.init(gpa, .{ .width = 1024, .height = 1024 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{ .scale = scale, .kerning = kerning });
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var result: Rendered = undefined;
    var lines: [128]text.Line = undefined;
    var tree: Tree = .init(&result.tree_nodes, &lines);
    result.toasts = .empty;
    result.dialog = .empty;
    result.alert = .empty;
    result.lock_screen = .empty;
    if (scene == .alert) {
        _ = alert.update(&result.alert, .{ .show = .{
            .kind = .err,
            .title = "Config error on line 14",
            .description = "Unknown key \"font.sizee\"; keeping previous config.",
        } });
        _ = alert.update(&result.alert, .{ .tick = Theme.duration });
    }
    if (scene == .lock_screen) {
        _ = lock_screen.update(&result.lock_screen, .{ .sync = .{
            .tone = .warning,
            .title = "Break time",
            .subtitle = "Focus cycle 2 of 4",
            .prompt = "Look 20 feet away and rest your eyes.",
            .remaining_s = 12,
            .total_s = 20,
            .steps_total = 4,
            .steps_done = 2,
            .scrim_alpha = 180,
            .focus = true,
        } });
        _ = lock_screen.update(&result.lock_screen, .{ .tick = Theme.duration });
    }
    if (scene == .dialog or scene == .dialog_cancel_focused or scene == .dialog_media) {
        _ = alert_dialog.update(&result.dialog, .{ .open = .{
            .media = if (scene == .dialog_media) icons.alert_triangle else 0,
            .title = "Close this window?",
            .body = "A program is still running: nvim. Closing the window ends it.",
            .actions = &.{
                .{ .label = "Cancel", .role = .dismiss, .key_cap = "Esc" },
                .{ .label = "Close window", .variant = .destructive },
            },
            .focus = 1,
        } });
        // Fully in, so the shot is the resting dialog rather than a fade.
        _ = alert_dialog.update(&result.dialog, .{ .tick = Theme.duration });
        if (scene == .dialog_cancel_focused) _ = alert_dialog.update(&result.dialog, .{ .focus = .next });
    }
    if (scene == .toasts) result.toasts.option.layout = .expanded;
    const pushes = [_]toast_stack.Push{
        .{ .title = "Couldn\u{2019}t save wellbeing data", .description = "AccessDenied in /home/user/.local/state/sagara/wellbeing", .kind = .err, .duration_ms = 5000 },
        .{ .title = "Configuration reloaded", .kind = .success, .duration_ms = 5000 },
        .{ .title = "Font: 14 (18 px at 125%, cell 11x22)", .duration_ms = 5000 },
    };
    for (pushes) |push| {
        // The earlier ones finish entering; the last is left halfway.
        _ = toast_stack.update(&result.toasts, .{ .tick = Theme.duration });
        _ = toast_stack.update(&result.toasts, .{ .push = push });
    }
    _ = toast_stack.update(&result.toasts, .{ .tick = if (scene == .toasts_stacked) Theme.duration else Theme.duration / 2 });

    result.marks = try build(&tree, scene, variant.theme(), &result.toasts, &result.dialog, &result.alert, &result.lock_screen);
    // The specimen sheet needs more vertical room than the overlay scenes.
    const scene_height: f32 = if (scene == .specimen) 700 else @floatFromInt(view_height);
    try tree.layout(font.measurer(), view_width, scene_height);
    if (scene == .toasts or scene == .toasts_stacked) {
        var table: memory.Table = .empty;
        _ = try toast_stack.place(&result.toasts, &tree, 0, &table, 0);
    }
    result.tree_len = tree.len;
    result.frame = try drawToFrame(&painter, &font, &atlas, &tree, view_width, scene_height, scale, background);
    result.instances = painter.len;
    return result;
}

fn drawToFrame(painter: *KitPainter, font: *KitFont, atlas: *Atlas, tree: *const Tree, logical_w: f32, logical_h: f32, scale: f32, background: Color) !Frame {
    const gpa = testing.allocator;
    const width: u32 = @intFromFloat(@round(logical_w * scale));
    const height: u32 = @intFromFloat(@round(logical_h * scale));

    var target: gl.GLuint = 0;
    gl.genTextures(1, &target);
    defer gl.deleteTextures(1, &target);
    gl.bindTexture(gl.TEXTURE_2D, target);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, @intCast(width), @intCast(height), 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    gl.bindTexture(gl.TEXTURE_2D, 0);
    var fbo: gl.GLuint = 0;
    gl.genFramebuffers(1, &fbo);
    defer gl.deleteFramebuffers(1, &fbo);
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    defer gl.bindFramebuffer(gl.FRAMEBUFFER, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, target, 0);
    try testing.expectEqual(@as(gl.GLenum, gl.FRAMEBUFFER_COMPLETE), gl.checkFramebufferStatus(gl.FRAMEBUFFER));

    gl.viewport(0, 0, @intCast(width), @intCast(height));
    gl.clearColor(
        @as(f32, @floatFromInt(background.r)) / 255.0,
        @as(f32, @floatFromInt(background.g)) / 255.0,
        @as(f32, @floatFromInt(background.b)) / 255.0,
        1,
    );
    gl.clear(gl.COLOR_BUFFER_BIT);

    painter.begin();
    try painter.paint(tree, font, atlas);
    painter.draw(atlas, @floatFromInt(width), @floatFromInt(height));

    // GL rows run bottom-up; store them top-down.
    const row = @as(usize, width) * 4;
    const raw = try gpa.alloc(u8, row * height);
    defer gpa.free(raw);
    gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
    gl.readPixels(0, 0, @intCast(width), @intCast(height), gl.RGBA, gl.UNSIGNED_BYTE, raw.ptr);
    gl.pixelStorei(gl.PACK_ALIGNMENT, 4);
    const pixels = try gpa.alloc(u8, raw.len);
    for (0..height) |y| @memcpy(pixels[y * row ..][0..row], raw[(height - 1 - y) * row ..][0..row]);

    return .{ .width = width, .height = height, .pixels = pixels, .scale = scale };
}

test "KitPainter: an arc instance is the square around its centre" {
    const arc: Tree.Arc = .{
        .radius = 10,
        .thickness = 4,
        .start = 1,
        .sweep = 2,
        .fill = .{ .r = 1, .g = 2, .b = 3, .a = 255 },
        .caps = .round,
    };
    const clip: KitPainter.Clip = .{ 0, 110, 400, 400 };
    const got = KitPainter.arcInstance(arc, .{ .x = 100, .y = 50, .w = 20, .h = 20 }, 2, clip);
    try testing.expectEqual([4]f32{ 200, 100, 40, 40 }, got.rect);
    try testing.expectEqual([2]f32{ 20, -8 }, got.params);
    try testing.expectEqual([2]f32{ 1, 2 }, got.arc);
    try testing.expectEqual(KitPainter.Kind.arc, got.kind);
    // A scrolled donut is cut where its region ends, as boxes and glyphs
    // are.
    try testing.expectEqual(clip, got.clip);

    // A non-square rectangle (an overlay arc filling a tall parent) centres
    // vertically on its height, where hit-testing finds it.
    const tall = KitPainter.arcInstance(arc, .{ .x = 0, .y = 0, .w = 20, .h = 60 }, 1, clip);
    try testing.expectEqual([4]f32{ 0, 20, 20, 20 }, tall.rect);
}

test "KitPainter: a toast is a filled, bordered box with text, over an untouched background" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.overlay, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;
        var name_buffer: [48]u8 = undefined;
        try frame.save(try std.fmt.bufPrint(&name_buffer, "overlay-dark-{d}", .{@as(u32, @intFromFloat(scale * 100))}));

        const box = rendered.rect(rendered.marks.toast);
        const middle = box.y + box.h / 2;
        // Inside the padding, clear of the border, the icon and the corners.
        try testing.expectEqual(rgb(theme.popover), frame.at(box.x + 6, middle));
        // The hairline: white at 10% over the popover color.
        const edge = frame.at(box.x, middle);
        try testing.expect(edge[0] > theme.popover.r + 8 and edge[0] < theme.popover.r + 40);
        // Just outside, and far away: the terminal background.
        try testing.expectEqual(rgb(terminal_dark), frame.at(box.x - 3, middle));
        try testing.expectEqual(rgb(terminal_dark), frame.at(40, 200));
        // The corner is rounded: the box's own corner pixel stays background.
        try testing.expectEqual(rgb(terminal_dark), frame.at(box.x + 0.5, box.y + 0.5));
        // The title drew ink.
        try testing.expect(frame.countNot(rendered.rect(rendered.marks.title), rgb(theme.popover)) > 200);
        try testing.expect(rendered.instances > 100);
    }
}

test "KitPainter: the toast stack, with its newest toast halfway in" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.toasts, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;
        var name_buffer: [48]u8 = undefined;
        try frame.save(try std.fmt.bufPrint(&name_buffer, "toasts-dark-{d}", .{@as(u32, @intFromFloat(scale * 100))}));

        const entries = rendered.toasts.visible();
        try testing.expectEqual(3, entries.len);
        // At rest: the popover color inside the padding.
        const settled = rendered.card(entries[1].serial);
        try testing.expectEqual(rgb(theme.popover), frame.at(settled.x + 6, settled.y + settled.h / 2));
        // Halfway in time it is 87.5% present: between the terminal and the
        // popover color, nearer the popover.
        const entering = rendered.card(entries[2].serial);
        const blended = frame.at(entering.x + 6, entering.y + entering.h / 2);
        try testing.expect(blended[0] > terminal_dark.r + 3 and blended[0] < theme.popover.r);
        // The stack keeps its margin: 24 px from the right edge.
        try testing.expectEqual(view_width - 24, settled.x + settled.w);
        try testing.expectEqual(rgb(terminal_dark), frame.at(view_width - 12, settled.y + settled.h / 2));
    }
}

test "KitPainter: stacked toast deck renders front full-width card with peeking narrowed rims behind" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.toasts_stacked, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;

        const entries = rendered.toasts.visible();
        try testing.expectEqual(3, entries.len);
        const oldest = rendered.card(entries[0].serial);
        const middle = rendered.card(entries[1].serial);
        const front = rendered.card(entries[2].serial);

        // Front sits at full width against the right margin; behind cards peek upward and narrow.
        try testing.expectEqual(view_width - 24, front.x + front.w);
        try testing.expect(oldest.w < middle.w and middle.w < front.w);
        try testing.expectApproxEqAbs(front.y - toast_stack.peek, middle.y, 1e-3);
        try testing.expectApproxEqAbs(front.y - 2 * toast_stack.peek, oldest.y, 1e-3);

        // Peeking rims show clean popover fill with no hidden text/icon bleeding through;
        // the corner cut outside the narrower oldest card stays terminal background.
        try testing.expectEqual(rgb(theme.popover), frame.at(middle.x + middle.w / 2, middle.y + 6));
        try testing.expectEqual(rgb(theme.popover), frame.at(oldest.x + oldest.w / 2, oldest.y + 6));
        try testing.expectEqual(rgb(terminal_dark), frame.at(front.x + 2, oldest.y + 4));
    }
}

test "KitPainter: a toast's icon is a line drawing in its kind's color" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.toasts, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;

        // The first toast is an error: its card, a slot, then the icon.
        var icon_rect: ?Tree.Rect = null;
        for (rendered.tree_nodes[0..rendered.tree_len]) |node| {
            switch (node.content) {
                .icon => |icon| if (icon.codepoint == icons.circle_x) {
                    icon_rect = node.rect;
                },
                else => {},
            }
        }
        const rect = icon_rect.?;
        try testing.expectEqual(@as(f32, Theme.icon), rect.w);
        const area: u32 = @intFromFloat(@round(rect.w * scale) * @round(rect.h * scale));
        const inked = frame.countNot(rect, rgb(theme.popover));
        // A circle with a cross: more than a few pixels, far less than the
        // filled disc that stood in for icons before.
        try testing.expect(inked * 100 > area * 15);
        try testing.expect(inked * 100 < area * 65);
        // Its ink is the destructive color, not the text's.
        var reddest: u8 = 0;
        var y = rect.y;
        while (y < rect.y + rect.h) : (y += 1 / scale) {
            var x = rect.x;
            while (x < rect.x + rect.w) : (x += 1 / scale) {
                const pixel = frame.at(x, y);
                if (pixel[0] > reddest and pixel[1] < pixel[0] / 2 + 40) reddest = pixel[0];
            }
        }
        try testing.expect(reddest > 200);
    }
}

test "KitPainter: a dialog sits on a scrim that darkens the terminal behind it" {
    var rendered = try render(.dialog, .light, terminal_light, 1, .pairs);
    defer rendered.frame.deinit();
    const frame = &rendered.frame;
    const theme = &Theme.light;
    try frame.save("dialog-light-100");

    const box = rendered.rect(rendered.marks.dialog);
    try testing.expectEqual(rgb(theme.popover), frame.at(box.x + 12, box.y + box.h / 2));
    // Black at 50% over the terminal background, within rounding.
    const dimmed = frame.at(20, 20);
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(terminal_light.r)) / 2, @as(f32, @floatFromInt(dimmed[0])), 2);
    // The confirm button uses a translucent destructive tint over the card, with destructive text ink.
    const confirm = rendered.rect(rendered.marks.confirm);
    const pad = frame.at(confirm.x + 6, confirm.y + confirm.h / 2);
    try testing.expect(pad[0] > pad[1] + 15 and pad[0] > pad[2] + 15);
    try testing.expect(frame.countNot(confirm, pad) > 100);
}

test "KitPainter: the focus ring is a band around a button, not a fill behind it" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.dialog_cancel_focused, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;
        var name_buffer: [48]u8 = undefined;
        try frame.save(try std.fmt.bufPrint(&name_buffer, "dialog-dark-{d}-cancel-focused", .{@as(u32, @intFromFloat(scale * 100))}));

        const cancel = rendered.rect(rendered.marks.cancel);
        const middle = cancel.y + cancel.h / 2;
        // Cancel is an outline button: inside its padding the card shows.
        try testing.expectEqual(rgb(theme.popover), frame.at(cancel.x + 6, middle));
        // Two pixels outside its edge is the ring: lighter than the card.
        const ring = frame.at(cancel.x - 2, middle);
        try testing.expect(ring[0] > theme.popover.r + 20);
        // Past the ring's three pixels, the card again.
        try testing.expectEqual(rgb(theme.popover), frame.at(cancel.x - 5, middle));
        // Confirm lost the ring.
        const confirm = rendered.rect(rendered.marks.confirm);
        try testing.expectEqual(rgb(theme.popover), frame.at(confirm.x - 2, confirm.y + confirm.h / 2));
    }
}

test "KitPainter: a clipping box cuts its descendants at its edges" {
    for ([_]f32{ 1, 1.25, 1.5 }) |scale| {
        var rendered = try render(.clip, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const box = rendered.rect(rendered.marks.clip);
        const theme = &Theme.dark;
        try frame.save(if (scale == 1) "clip-dark-100" else if (scale == 1.25) "clip-dark-125" else "clip-dark-150");

        // Inside: the red bar, then the text wrapped to the box's width,
        // which pushes the blue box out of it entirely.
        try testing.expectEqual(rgb(theme.destructive), frame.at(box.x + 50, box.y + 15));
        const area = layout.snap(box, scale);
        try testing.expectEqual(@as(u32, @intCast(area.w * area.h)), frame.countNot(box, rgb(theme.info)));
        try testing.expect(frame.countNot(.{ .x = box.x, .y = box.y + 30, .w = box.w, .h = 30 }, rgb(terminal_dark)) > 0);
        // Right of the box and below it, nothing of either is drawn.
        try testing.expectEqual(0, frame.countNot(.{ .x = box.x + box.w, .y = box.y, .w = 300, .h = box.h }, rgb(terminal_dark)));
        try testing.expectEqual(0, frame.countNot(.{ .x = box.x, .y = box.y + box.h, .w = box.w, .h = 200 }, rgb(terminal_dark)));
        // Glyphs wholly outside are not even sent to the GPU: fewer
        // instances than the two visible boxes and every glyph.
        var glyphs: u32 = 0;
        for (clip_text) |byte| glyphs += @intFromBool(byte != ' ');
        try testing.expect(rendered.instances < 2 + glyphs);
    }
}

test "KitPainter: screenshots of the remaining variants" {
    if (@import("test_options").kit_shots.len == 0) return error.SkipZigTest;
    const shots = [_]struct { Scene, Theme.Variant, Color, f32, KitFont.Kerning, []const u8 }{
        .{ .overlay, .light, terminal_light, 1, .pairs, "overlay-light-100" },
        .{ .dialog, .dark, terminal_dark, 1, .pairs, "dialog-dark-100" },
        .{ .dialog, .dark, terminal_dark, 1.25, .pairs, "dialog-dark-125" },
        .{ .dialog, .dark, terminal_dark, 1.5, .pairs, "dialog-dark-150" },
        .{ .dialog, .dark, terminal_dark, 1, .off, "dialog-dark-100-no-kerning" },
        .{ .overlay, .dark, terminal_dark, 1, .off, "overlay-dark-100-no-kerning" },
        .{ .toasts, .light, terminal_light, 1, .pairs, "toasts-light-100" },
        .{ .dialog_media, .dark, terminal_dark, 1, .pairs, "dialog-media-dark-100" },
        .{ .dialog_media, .light, terminal_light, 1, .pairs, "dialog-media-light-100" },
        .{ .alert, .light, terminal_light, 1, .pairs, "alert-light-100" },
        .{ .lock_screen, .light, terminal_light, 1, .pairs, "lock-screen-light-100" },
    };
    for (shots) |shot| {
        var rendered = try render(shot[0], shot[1], shot[2], shot[3], shot[4]);
        defer rendered.frame.deinit();
        try rendered.frame.save(shot[5]);
    }
}

test "KitPainter: the specimen sheet draws every component in both themes" {
    for ([_]Theme.Variant{ .dark, .light }) |variant| {
        var rendered = try render(.specimen, variant, terminal_dark, 1, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = variant.theme();
        try frame.save(if (variant == .dark) "specimen-dark-100" else "specimen-light-100");

        // The sheet covers the terminal.
        try testing.expectEqual(rgb(theme.background), frame.at(4, 4));
        // A disabled button is its normal self at half opacity over the
        // sheet, so its face is neither color.
        const normal = rendered.rect(rendered.marks.confirm);
        const disabled = rendered.rect(rendered.marks.cancel);
        try testing.expectEqual(rgb(theme.primary), frame.at(normal.x + 6, normal.y + normal.h / 2));
        const faded = frame.at(disabled.x + 6, disabled.y + disabled.h / 2);
        try testing.expect(!std.mem.eql(u8, &faded, &rgb(theme.primary)));
        try testing.expect(!std.mem.eql(u8, &faded, &rgb(theme.background)));

        // Every component added to the sheet has a measured rectangle.
        const marks = rendered.marks;
        const component_marks = [_]Tree.Index{
            marks.separator,      marks.tabs,        marks.tabs_line, marks.checkbox,
            marks.switch_control, marks.slider,      marks.input,     marks.callout,
            marks.card,           marks.collapsible, marks.field,     marks.scroll_area,
            marks.button_group,   marks.input_group,
        };
        for (component_marks) |mark| {
            try testing.expect(mark != Tree.none);
            const rect = rendered.rect(mark);
            try testing.expect(rect.w > 0 and rect.h > 0);
        }

        // The line indicator sits just inside the bottom of its face (the
        // face, its label and the indicator are the three nodes of a
        // line-variant tab).
        const line_face = rendered.rect(marks.tabs_line);
        const line_mark = rendered.rect(marks.tabs_line + 2);
        try testing.expectEqual(
            line_face.y + line_face.h - tabs.vertical_pad - tabs.indicator,
            line_mark.y,
        );

        // The separator and the card use their theme fills.
        try testing.expectEqual(theme.border, rendered.tree_nodes[marks.separator].box.fill);
        try testing.expectEqual(theme.card, rendered.tree_nodes[marks.card].box.fill);
    }
}

test "KitPainter: more instances than fit is an error" {
    try testGlContext();
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [4]Tree.Node = undefined;
    var lines: [4]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    _ = try tree.text("x" ** (KitPainter.capacity + 1), .{ .color = Theme.dark.foreground });
    try tree.layout(font.measurer(), 100_000, 100);

    painter.begin();
    try testing.expectError(error.OutOfInstances, painter.paint(&tree, &font, &atlas));
    try testing.expectEqual(KitPainter.capacity, painter.len);
}

test "KitPainter: persistent alert banner renders top-center with close action" {
    for ([_]f32{ 1, 1.5 }) |scale| {
        var rendered = try render(.alert, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;
        var name_buffer: [48]u8 = undefined;
        try frame.save(try std.fmt.bufPrint(&name_buffer, "alert-dark-{d}", .{@as(u32, @intFromFloat(scale * 100))}));

        const card_rect = rendered.rect(rendered.marks.alert_card);
        try testing.expectApproxEqAbs(@as(f32, view_width) / 2, card_rect.x + card_rect.w / 2, 1.0);
        try testing.expectEqual(@as(f32, alert.margin), card_rect.y);
        try testing.expectEqual(rgb(theme.popover), frame.at(card_rect.x + 12, card_rect.y + card_rect.h / 2));
        try testing.expectEqual(rgb(terminal_dark), frame.at(20, 20));
        try testing.expect(frame.countNot(card_rect, rgb(theme.popover)) > 200);
        const close_btn = rendered.rect(rendered.marks.alert_close);
        try testing.expect(frame.countNot(close_btn, rgb(theme.popover)) > 10);
    }
}

test "KitPainter: lock screen renders dimmed scrim, progress bar and unlock button" {
    for ([_]f32{ 1, 1.5 }) |scale| {
        var rendered = try render(.lock_screen, .dark, terminal_dark, scale, .pairs);
        defer rendered.frame.deinit();
        const frame = &rendered.frame;
        const theme = &Theme.dark;
        var name_buffer: [48]u8 = undefined;
        try frame.save(try std.fmt.bufPrint(&name_buffer, "lock-screen-dark-{d}", .{@as(u32, @intFromFloat(scale * 100))}));

        const card_rect = rendered.rect(rendered.marks.lock_card);
        try testing.expectEqual(rgb(theme.popover), frame.at(card_rect.x + 12, card_rect.y + card_rect.h / 2));
        // Scrim darkens terminal behind the lock card.
        const outside = frame.at(20, 20);
        try testing.expect(outside[0] < terminal_dark.r);
        try testing.expect(frame.countNot(card_rect, rgb(theme.popover)) > 400);
        const unlock = rendered.rect(rendered.marks.lock_unlock);
        try testing.expect(frame.countNot(unlock, rgb(theme.popover)) > 100);
    }
}

test "KitPainter: border_sweep draws clockwise rounded border progress" {
    try testGlContext();
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [4]Tree.Node = undefined;
    var lines: [4]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const sweep_val: u16 = 16384; // ~25%: top-right quadrant from top-center to right-middle
    const border_color: Color = .{ .r = 60, .g = 140, .b = 250, .a = 255 };
    _ = try tree.borderSweep(sweep_val, .{
        .width = .{ .fixed = 80 },
        .height = .{ .fixed = 80 },
        .radius = 12,
        .border_width = 4,
        .border = border_color,
    });
    try tree.layout(font.measurer(), 100, 100);

    var target: gl.GLuint = 0;
    gl.genTextures(1, &target);
    defer gl.deleteTextures(1, &target);
    gl.bindTexture(gl.TEXTURE_2D, target);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 100, 100, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    gl.bindTexture(gl.TEXTURE_2D, 0);
    var fbo: gl.GLuint = 0;
    gl.genFramebuffers(1, &fbo);
    defer gl.deleteFramebuffers(1, &fbo);
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    defer gl.bindFramebuffer(gl.FRAMEBUFFER, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, target, 0);
    try testing.expectEqual(@as(gl.GLenum, gl.FRAMEBUFFER_COMPLETE), gl.checkFramebufferStatus(gl.FRAMEBUFFER));

    gl.viewport(0, 0, 100, 100);
    gl.clearColor(0, 0, 0, 1);
    gl.clear(gl.COLOR_BUFFER_BIT);

    painter.begin();
    try painter.paint(&tree, &font, &atlas);
    try testing.expectEqual(@as(u32, 1), painter.len);
    try testing.expectApproxEqAbs(@as(f32, 0.25), painter.instances[0].arc[0], 0.001);
    painter.draw(&atlas, 100, 100);

    var raw: [100 * 100 * 4]u8 = undefined;
    gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
    gl.readPixels(0, 0, 100, 100, gl.RGBA, gl.UNSIGNED_BYTE, &raw);
    gl.pixelStorei(gl.PACK_ALIGNMENT, 4);
    // GL rows run bottom-up: top-down row `y` lives at GL row `99 - y`.
    var top_right_pixels: usize = 0;
    var bottom_left_pixels: usize = 0;
    for (0..80) |y| {
        const gl_row = 99 - y;
        for (0..80) |x| {
            const offset = (gl_row * 100 + x) * 4;
            if (raw[offset + 2] > 180) {
                if (x > 42 and y < 40) top_right_pixels += 1;
                if (x < 38 and y > 42) bottom_left_pixels += 1;
            }
        }
    }
    try testing.expect(top_right_pixels > 40);
    try testing.expectEqual(@as(usize, 0), bottom_left_pixels);
}

test "KitPainter: text alignment shifts lines and wrap = .none / .ellipsis clip without overdraw" {
    try testGlContext();
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [8]Tree.Node = undefined;
    var lines: [8]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const col = try tree.open(.{ .width = .{ .fixed = 120 }, .gap = 4 });
    _ = try tree.text("Hi", .{ .color = Theme.dark.foreground, .width = .fill, .alignment = .center });
    _ = try tree.text("Hi", .{ .color = Theme.dark.foreground, .width = .fill, .alignment = .end });
    _ = try tree.text("This long label needs ellipsis truncation", .{ .color = Theme.dark.foreground, .width = .fill, .wrap = .ellipsis });
    _ = try tree.text("This long label is nowrap clipped", .{ .color = Theme.dark.foreground, .width = .fill, .wrap = .none });
    tree.close(col);
    try tree.layout(font.measurer(), 200, 200);

    painter.begin();
    try painter.paint(&tree, &font, &atlas);

    // Inspect the glyphs emitted for each of the four text nodes:
    // center "Hi" sits in the middle of [0, 120]; end "Hi" sits at the right edge;
    // ellipsis line ends before x = 120; nowrap line carries a [0, 0, 120, ...] clip rect.
    const centered_line = tree.lines.slice(tree.nodes[1].content.text.first_line, 1)[0];
    const center_x_min = (120 - centered_line.width) / 2 - 2;
    const end_x_min = (120 - centered_line.width) - 2;

    try testing.expect(painter.len > 6);
    // First two glyphs belong to centered "Hi".
    try testing.expect(painter.instances[0].rect[0] >= center_x_min);
    // Next two glyphs belong to right-aligned "Hi".
    try testing.expect(painter.instances[2].rect[0] >= end_x_min);
    // Notice the ellipsis line was truncated (< bytes.len) and all of its glyphs fit inside 120 px.
    const ell_t = tree.nodes[3].content.text;
    const ell_line = tree.lines.slice(ell_t.first_line, 1)[0];
    try testing.expect(ell_line.end < ell_t.bytes.len);
    for (painter.instances[0..painter.len]) |inst| {
        if (inst.rect[1] >= 44 and inst.rect[1] < 64) {
            try testing.expect(inst.rect[0] + inst.rect[2] <= 121);
        }
        // Row 4 (.wrap = .none at y = 72) is clipped cleanly at node right edge 120.
        if (inst.rect[1] >= 68) {
            try testing.expectEqual(@as(i16, 120), inst.clip[2]);
        }
    }
}

test "KitPainter: rounded overflow clip cuts children cleanly at corners" {
    try testGlContext();
    const theme = &Theme.dark;
    for ([_]f32{ 1, 1.5 }) |scale| {
        var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
        defer atlas.deinit();
        var font = try KitFont.init(inter, .{ .scale = scale });
        defer font.deinit();
        var painter = try KitPainter.init();
        defer painter.deinit();

        var nodes: [8]Tree.Node = undefined;
        var lines: [8]text.Line = undefined;
        var tree: Tree = .init(&nodes, &lines);
        const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        const rounded = try tree.open(.{
            .width = .{ .fixed = 100 },
            .height = .{ .fixed = 100 },
            .overflow = .clip,
            .radius = 12,
        });
        _ = try tree.leaf(.{ .width = .fill, .height = .fill, .fill = theme.destructive });
        tree.close(rounded);
        tree.close(root);
        try tree.layout(font.measurer(), 160, 160);

        var frame = try drawToFrame(&painter, &font, &atlas, &tree, 160, 160, scale, terminal_dark);
        defer frame.deinit();

        try testing.expectEqual(rgb(theme.destructive), frame.at(70, 70));
        try testing.expectEqual(rgb(terminal_dark), frame.at(21, 21));
        try testing.expectEqual(rgb(terminal_dark), frame.at(118, 21));
        try testing.expectEqual(rgb(terminal_dark), frame.at(21, 118));
        try testing.expectEqual(rgb(terminal_dark), frame.at(118, 118));
    }
}

test "KitPainter: bordered rounded clip insets child clip inside its border" {
    try testGlContext();
    const theme = &Theme.dark;
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [8]Tree.Node = undefined;
    var lines: [8]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
    const rounded = try tree.open(.{
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 100 },
        .padding = .all(1),
        .overflow = .clip,
        .fill = theme.popover,
        .border = theme.info,
        .border_width = 1,
        .radius = 12,
    });
    _ = try tree.leaf(.{ .width = .fill, .height = .fill, .fill = theme.destructive });
    tree.close(rounded);
    tree.close(root);
    try tree.layout(font.measurer(), 160, 160);

    var frame = try drawToFrame(&painter, &font, &atlas, &tree, 160, 160, 1, terminal_dark);
    defer frame.deinit();

    // Outside corner stays background; corner border pixel is blue (not painted over by red);
    // straight top border stays blue; interior corner pixel inside the border is red.
    try testing.expectEqual(rgb(terminal_dark), frame.at(21, 21));
    try testing.expectEqual(rgb(theme.info), frame.at(70, 20));
    const corner_border = frame.at(23, 23);
    try testing.expect(corner_border[2] > corner_border[0]);
    try testing.expectEqual(rgb(theme.destructive), frame.at(26, 26));
}

test "KitPainter: inner square clip and nowrap text keep outer rounded clip" {
    try testGlContext();
    const theme = &Theme.dark;
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [16]Tree.Node = undefined;
    var lines: [16]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
    const outer = try tree.open(.{
        .width = .{ .fixed = 120 },
        .height = .{ .fixed = 120 },
        .overflow = .clip,
        .radius = 16,
    });
    const inner = try tree.open(.{
        .width = .fill,
        .height = .fill,
        .overflow = .clip,
    });
    _ = try tree.leaf(.{ .overlay = true, .width = .fill, .height = .fill, .fill = theme.destructive });
    _ = try tree.text("This long text exercises nowrap horizontal clip", .{
        .color = theme.foreground,
        .width = .fill,
        .wrap = .none,
    });
    tree.close(inner);
    tree.close(outer);
    tree.close(root);
    try tree.layout(font.measurer(), 180, 180);

    var frame = try drawToFrame(&painter, &font, &atlas, &tree, 180, 180, 1, terminal_dark);
    defer frame.deinit();

    // Inner fill and glyphs inherit the outer rounded clip despite the inner square clip
    // and nowrap rectangular clip narrowing.
    try testing.expectEqual(rgb(terminal_dark), frame.at(22, 22));
    try testing.expectEqual(rgb(theme.destructive), frame.at(80, 80));
    try testing.expect(painter.len > 2);
    for (painter.instances[0..painter.len]) |inst| {
        try testing.expectEqual(@as(f32, 16), inst.clip_radius);
        try testing.expectEqual([4]i16{ 20, 20, 140, 140 }, inst.clip_round);
    }
}

test "KitPainter: nested rounded clip and thin-border rounded clip preserve outer corners and border inset" {
    try testGlContext();
    const theme = &Theme.dark;
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [16]Tree.Node = undefined;
    var lines: [8]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 20 });
    // Case 1: Outer rounded clip (radius 16) containing a flush inner rounded clip (radius 4).
    const outer = try tree.open(.{
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 60 },
        .overflow = .clip,
        .radius = 16,
    });
    const inner = try tree.open(.{
        .width = .fill,
        .height = .fill,
        .overflow = .clip,
        .radius = 4,
    });
    _ = try tree.leaf(.{ .overlay = true, .width = .fill, .height = .fill, .fill = theme.destructive });
    tree.close(inner);
    tree.close(outer);

    // Case 2: Rounded clip where radius (2) <= border_width (4) -> inner clip_radius == 0,
    // yet children must still be inset by the 4px border so the border is not painted over.
    const bordered = try tree.open(.{
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 60 },
        .overflow = .clip,
        .radius = 2,
        .border = theme.primary,
        .border_width = 4,
    });
    _ = try tree.leaf(.{ .overlay = true, .width = .fill, .height = .fill, .fill = theme.destructive });
    tree.close(bordered);
    tree.close(root);
    try tree.layout(font.measurer(), 200, 200);

    var frame = try drawToFrame(&painter, &font, &atlas, &tree, 200, 200, 1, terminal_dark);
    defer frame.deinit();

    // Case 1: (22, 22) is outside the 16px outer corner arc -> remains background, not destructive.
    try testing.expectEqual(rgb(terminal_dark), frame.at(22, 22));
    try testing.expectEqual(rgb(theme.destructive), frame.at(50, 50));

    // Case 2: bordered box sits at y = [100..160]. Top border at (50, 101) stays primary, interior at (50, 110) is destructive.
    try testing.expectEqual(rgb(theme.primary), frame.at(50, 101));
    try testing.expectEqual(rgb(theme.destructive), frame.at(50, 110));
}

test "KitPainter: chart border pill sweep and half_rings corner clip" {
    try testGlContext();
    const theme = &Theme.dark;
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [32]Tree.Node = undefined;
    var lines: [16]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 20 });

    // 1. Stadium border pill at (20, 20), 200x100 (radius 50), 50% clockwise sweep.
    const pill = try chart.openBorderPill(&tree, .{
        .width = .{ .fixed = 200 },
        .height = .{ .fixed = 100 },
        .pill_height = 100,
        .border_width = 6,
        .track = theme.muted,
        .active = theme.info,
        .fraction = 0.5,
    });
    const inside = try tree.open(.{ .overlay = true, .width = .fill, .height = .fill, .main = .center, .cross = .center });
    _ = try tree.text("25:00", .{ .color = theme.foreground, .style = .xl_semibold, .figures = .tabular });
    tree.close(inside);
    tree.close(pill);

    // 2. Clipped card at (20, 140), 200x120 (radius 16) with bottom-right anchored half_rings.
    const clipped_card = try tree.open(.{
        .width = .{ .fixed = 200 },
        .height = .{ .fixed = 120 },
        .overflow = .clip,
        .fill = theme.popover,
        .radius = 16,
    });
    const corner = try tree.open(.{
        .overlay = true,
        .width = .fill,
        .height = .fill,
        .main = .end,
        .cross = .end,
        .padding = .{ .right = 10, .bottom = 10 },
    });
    const anchor = try tree.open(.{
        .width = .{ .fixed = 36 },
        .height = .{ .fixed = 36 },
        .main = .center,
        .cross = .center,
    });
    try chart.halfRingsArcs(&tree, theme, chart.HalfRings.fromCycle(.short_break, 0.5, 2, 4), .{
        .outer_radius = 58,
        .thickness = 6,
        .gap = 5,
    });
    _ = try tree.leaf(.{
        .width = .{ .fixed = 36 },
        .height = .{ .fixed = 36 },
        .fill = theme.secondary,
        .radius = 18,
    });
    tree.close(anchor);
    tree.close(corner);
    tree.close(clipped_card);
    tree.close(root);

    try tree.layout(font.measurer(), 260, 290);
    var frame = try drawToFrame(&painter, &font, &atlas, &tree, 260, 290, 1, terminal_dark);
    defer frame.deinit();

    // Stadium pill: outside top-left rounded corner (22, 22) stays terminal_dark;
    // right semicircle apex at (217, 70) is swept by theme.info;
    // left semicircle apex at (23, 70) is unswept track (theme.muted).
    try testing.expectEqual(rgb(terminal_dark), frame.at(22, 22));
    try testing.expectEqual(rgb(theme.info), frame.at(217, 70));
    try testing.expectEqual(rgb(theme.muted), frame.at(23, 70));

    // Clipped half_rings card at x=[20..220], y=[140..260]:
    // Anchor center is at (220 - 10 - 18, 260 - 10 - 18) = (192, 232).
    // Outer ring (radius 58, thickness 6 -> r in [52..58]) directly above center at (192, 232 - 55) = (192, 177)
    // is at 0 deg (within [270..90] deg top semicircle sweep) and renders theme.info.
    try testing.expectEqual(rgb(theme.info), frame.at(192, 177));
    // Middle ring (radius 47, thickness 6 -> cl = 44, split into 4 segments over [270..90] deg):
    // 292.5 deg (segment 0 mid) and 337.5 deg (segment 1 mid) render active theme.success;
    // 0 deg (192, 188) sits in the transparent separator gap between segments 1 and 2 (theme.popover);
    // 22.5 deg (segment 2 mid) renders unswept theme.muted.
    try testing.expectEqual(rgb(theme.success), frame.at(151, 215));
    try testing.expectEqual(rgb(theme.success), frame.at(175, 191));
    try testing.expectEqual(rgb(theme.popover), frame.at(192, 188));
    try testing.expectEqual(rgb(theme.muted), frame.at(209, 191));
    // Inner ring (radius 36, thickness 6 -> r in [30..36], 50% sweep -> [270..360] deg)
    // upper-left of center at 315 deg: (192 - 23, 232 - 23) = (169, 209) renders theme.foreground.
    try testing.expectEqual(rgb(theme.foreground), frame.at(169, 209));
    // Pixels outside the card's right edge (where the 58px radius rings extend to x = 192 + 55 = 247 > 220)
    // stay terminal_dark.
    try testing.expectEqual(rgb(terminal_dark), frame.at(225, 232));
    try testing.expectEqual(rgb(terminal_dark), frame.at(192, 265));
    try testing.expectEqual(rgb(terminal_dark), frame.at(218, 258));
}

test "KitPainter: coil draws serpentine active legs, U-turns, and track over clean gaps" {
    try testGlContext();
    const theme = &Theme.dark;
    var atlas = try Atlas.init(testing.allocator, .{ .width = 512, .height = 512 });
    defer atlas.deinit();
    var font = try KitFont.init(inter, .{});
    defer font.deinit();
    var painter = try KitPainter.init();
    defer painter.deinit();

    var nodes: [8]Tree.Node = undefined;
    var lines: [4]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);
    const root = try tree.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
    // 100x80 coil at (20, 20), 6 columns, thickness 6 -> span_x = 94, pitch = 18.8, r = 9.4,
    // y_turn = 40 - 9.4 - 3 = 27.6 (center y = 60). Half progress fills columns 0..2 and leaves 3..5 in track.
    try chart.coil(&tree, .{
        .width = .{ .fixed = 100 },
        .height = .{ .fixed = 80 },
        .fill = theme.info,
        .track = theme.muted,
        .fraction = 0.5,
        .thickness = 6,
        .columns = 6,
    });
    tree.close(root);

    try tree.layout(font.measurer(), 140, 120);
    var frame = try drawToFrame(&painter, &font, &atlas, &tree, 140, 120, 1, terminal_dark);
    defer frame.deinit();

    // Column 0 center x = 20 + 3 = 23, midpoint y = 60 -> active theme.info.
    try testing.expectEqual(rgb(theme.info), frame.at(23, 60));
    // Bottom U-turn 0 apex at x = 23 + 9.4 ~= 32, y = 60 + 27.6 + 9.4 = 97 -> active theme.info.
    try testing.expectEqual(rgb(theme.info), frame.at(32, 97));
    // Gap between column 0 (x=23) and column 1 (x=41.8) at midpoint x = 32, y = 60 -> background terminal_dark.
    try testing.expectEqual(rgb(terminal_dark), frame.at(32, 60));
    // Column 5 center x = 20 + 97 = 117, midpoint y = 60 -> unfilled track theme.muted.
    try testing.expectEqual(rgb(theme.muted), frame.at(117, 60));
}
