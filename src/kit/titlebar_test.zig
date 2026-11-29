//! Tests for `kit/titlebar.zig`: hit-testing priority, tiling/fullscreen/macOS
//! inset rules, double-click thresholds, and zero-alloc Tree node budgets.

const std = @import("std");
const testing = std.testing;

const chrome = @import("../chrome.zig");
const Theme = @import("Theme.zig");
const Tree = @import("Tree.zig");
const text = @import("text.zig");
const titlebar = @import("titlebar.zig");

test "titlebar: effectiveHeight collapses on server, none, and fullscreen" {
    const active: chrome.State = .{ .activated = true };
    try testing.expectEqual(@as(f32, 0), titlebar.effectiveHeight(.server, active, .zero));
    try testing.expectEqual(@as(f32, 0), titlebar.effectiveHeight(.none, active, .zero));
    try testing.expectEqual(titlebar.height, titlebar.effectiveHeight(.client, active, .zero));

    const fs: chrome.State = .{ .activated = true, .fullscreen = true };
    try testing.expectEqual(@as(f32, 0), titlebar.effectiveHeight(.client, fs, .zero));

    const tall_inset: chrome.Insets = .{ .top = 40, .left = 78, .right = 0 };
    try testing.expectEqual(@as(f32, 40), titlebar.effectiveHeight(.client, active, tall_inset));
}

test "titlebar: hitTest prioritizes floating resize edges, then buttons, then drag area" {
    const floating: chrome.State = .{ .activated = true };
    const caps: chrome.Capabilities = .default;
    const w: f32 = 800;
    const h: f32 = 600;

    // Corners & edges on floating Linux window.
    try testing.expectEqual(titlebar.HitRegion{ .resize = .top_left }, titlebar.hitTest(1, 1, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .top_right }, titlebar.hitTest(w - 1, 1, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .bottom_left }, titlebar.hitTest(1, h - 1, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .bottom_right }, titlebar.hitTest(w - 1, h - 1, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .top }, titlebar.hitTest(200, 2, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .left }, titlebar.hitTest(2, 200, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .right }, titlebar.hitTest(w - 2, 200, w, h, .client, floating, caps, .zero));
    try testing.expectEqual(titlebar.HitRegion{ .resize = .bottom }, titlebar.hitTest(200, h - 2, w, h, .client, floating, caps, .zero));

    // Close button on far right.
    const mid_y = titlebar.height * 0.5;
    const close_x = w - titlebar.pad_x - titlebar.button_size * 0.5;
    try testing.expectEqual(titlebar.HitRegion{ .button = .close }, titlebar.hitTest(close_x, mid_y, w, h, .client, floating, caps, .zero));

    // Maximize button next to close.
    const max_x = close_x - titlebar.button_size - titlebar.button_gap;
    try testing.expectEqual(titlebar.HitRegion{ .button = .maximize }, titlebar.hitTest(max_x, mid_y, w, h, .client, floating, caps, .zero));

    // Empty drag area in the center of the bar.
    try testing.expectEqual(titlebar.HitRegion.drag_area, titlebar.hitTest(200, mid_y, w, h, .client, floating, caps, .zero));

    // Content below the bar.
    try testing.expectEqual(titlebar.HitRegion.content, titlebar.hitTest(200, titlebar.height + 10, w, h, .client, floating, caps, .zero));
}

test "titlebar: tiled, maximized, and native-inset windows suppress resize borders and hidden buttons" {
    const w: f32 = 800;
    const h: f32 = 600;
    const mid_y = titlebar.height * 0.5;

    // Tiled window: no resize border, unsupported minimize/maximize hidden.
    const tiled: chrome.State = .{ .activated = true, .tiled_left = true };
    const tiling_caps: chrome.Capabilities = .{ .minimize = false, .maximize = false, .fullscreen = true };
    try testing.expectEqual(titlebar.HitRegion.drag_area, titlebar.hitTest(1, 1, w, h, .client, tiled, tiling_caps, .zero));

    const close_x = w - titlebar.pad_x - titlebar.button_size * 0.5;
    const where_max_was = close_x - titlebar.button_size - titlebar.button_gap;
    try testing.expectEqual(titlebar.HitRegion{ .button = .close }, titlebar.hitTest(close_x, mid_y, w, h, .client, tiled, tiling_caps, .zero));
    try testing.expectEqual(titlebar.HitRegion.drag_area, titlebar.hitTest(where_max_was, mid_y, w, h, .client, tiled, tiling_caps, .zero));

    // macOS hybrid insets: no custom resize borders, no duplicate right-side buttons.
    const macos: chrome.Insets = .{ .top = 28, .left = 78, .right = 0 };
    const floating: chrome.State = .{ .activated = true };
    try testing.expectEqual(titlebar.HitRegion.drag_area, titlebar.hitTest(1, 1, w, h, .client, floating, .default, macos));
    try testing.expectEqual(titlebar.HitRegion.drag_area, titlebar.hitTest(close_x, mid_y, w, h, .client, floating, .default, macos));
}

test "titlebar: DoubleClick respects interval and distance and resets after firing" {
    var dc: titlebar.DoubleClick = .empty;
    try testing.expect(!dc.record(1000, 100, 15, 400));
    try testing.expect(dc.record(1250, 102, 16, 400));
    // Triple click must not fire immediately again.
    try testing.expect(!dc.record(1300, 102, 16, 400));
    // Too far apart.
    try testing.expect(!dc.record(1350, 120, 16, 400));
    // Too slow.
    try testing.expect(!dc.record(2000, 120, 16, 400));
}

test "titlebar: view stays within node_max budget" {
    var nodes: [titlebar.node_max]Tree.Node = undefined;
    var lines: [titlebar.line_max]text.Line = undefined;
    var tree: Tree = .init(&nodes, &lines);

    const theme = Theme.dark;
    _ = try titlebar.view(&tree, &theme, .{
        .title = "Sagara",
        .width = 800,
        .state = .{ .activated = true },
        .capabilities = .default,
        .insets = .zero,
        .hovered = .close,
    });

    try testing.expect(tree.len <= titlebar.node_max);
    try testing.expect(tree.len > 3);
}
