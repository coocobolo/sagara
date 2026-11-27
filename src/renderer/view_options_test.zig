const std = @import("std");
const testing = std.testing;

const Config = @import("../config/Config.zig");
const Cursor = @import("Cursor.zig");
const Scrollbar = @import("Scrollbar.zig");
const Selection = @import("Selection.zig");
const view_options = @import("view_options.zig");

test "view_options.selection: maps Config.Selection onto Selection.Option" {
    const def = view_options.selection(.default);
    try testing.expectEqual(Selection.Option.default, def);

    const custom: Config.Selection = .{
        .classifier = .default,
        .opacity = 0.75,
        .border_color = .{ .r = 0xFF, .g = 0x80, .b = 0x00 },
        .border_opacity = 0.5,
        .border_width = 2.0,
        .border_style = .split,
        .radius = 6.0,
        .blur_radius = 12,
    };
    const mapped = view_options.selection(custom);
    try testing.expectApproxEqAbs(@as(f32, 0.75), mapped.fill_color[3], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0), mapped.border_color[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), mapped.border_color[1], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.0), mapped.border_color[2], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.5), mapped.border_color[3], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 2.0), mapped.border_width, 1e-6);
    try testing.expectEqual(Selection.BorderStyle.split, mapped.border_style);
    try testing.expectApproxEqAbs(@as(f32, 6.0), mapped.radius, 1e-6);
    try testing.expectEqual(@as(u8, 12), mapped.blur_radius);
}

test "view_options.cursor: maps Config.Cursor onto Cursor.Option" {
    try testing.expectEqual(@as(usize, 32), @sizeOf(Config.Cursor));
    try testing.expectEqual(Cursor.Option.default, view_options.cursor(.default));

    const custom: Config.Cursor = .{
        .opacity = 0.75,
        .radius = 2.5,
        .underline_thickness = 0.25,
        .underline_position = 0.9,
        .beam_thickness = 0.2,
        .hollow_border_width = 1.5,
        .blink_interval_ms = 300,
    };
    const mapped = view_options.cursor(custom);
    try testing.expectApproxEqAbs(@as(f32, 0.75), mapped.alpha, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 2.5), mapped.radius, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.25), mapped.underline_frac, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.9), mapped.bar_offset_y, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.2), mapped.bar_frac, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.5), mapped.hollow_border_width, 1e-6);
}

test "view_options.scrollbar: maps Config.Scrollbar onto Scrollbar.Option" {
    const def = view_options.scrollbar(.default);
    try testing.expectEqual(Scrollbar.Option.default, def);

    const custom: Config.Scrollbar = .{
        .width = 7.0,
        .hover_width = 11.0,
        .gap = 3.0,
        .min_thumb_height = 28.0,
        .radius = 6.0,
        .auto_hide = false,
        .auto_hide_opacity = 0.4,
        .track_color = .{ .r = 0x10, .g = 0x20, .b = 0x30 },
        .track_opacity = 0.3,
        .thumb_color = .{ .r = 0x40, .g = 0x50, .b = 0x60 },
        .thumb_opacity = 0.65,
        .thumb_hover_color = .{ .r = 0x80, .g = 0x90, .b = 0xA0 },
        .thumb_hover_opacity = 0.9,
    };
    const mapped = view_options.scrollbar(custom);
    try testing.expectApproxEqAbs(@as(f32, 7.0), mapped.width, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 11.0), mapped.hover_width, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 3.0), mapped.gap, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 28.0), mapped.min_thumb_height, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 6.0), mapped.radius, 1e-6);
    try testing.expect(!mapped.auto_hide);
    try testing.expectApproxEqAbs(@as(f32, 0.4), mapped.auto_hide_alpha, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 16.0 / 255.0), mapped.track_color[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.3), mapped.track_color[3], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 64.0 / 255.0), mapped.thumb_color[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.65), mapped.thumb_color[3], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), mapped.thumb_hover_color[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.9), mapped.thumb_hover_color[3], 1e-6);
}
