const std = @import("std");
const testing = std.testing;

const Config = @import("../config/Config.zig");
const decoration_section = @import("../config/decoration.zig");
const config_default = @import("../config/default.zig").default;
const hyperlink = @import("../config/hyperlink.zig");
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

test "view_options.decoration: one value carries config into both consumers" {
    var cfg = config_default;
    cfg.decoration.skip_ink = false;
    cfg.decoration.order = .under_text;
    cfg.decoration.alpha = 0.5;
    cfg.decoration.underline_offset_px = 2;
    cfg.decoration.double_gap_px = 3;
    cfg.decoration.phase = .run;
    cfg.decoration.underline_color = .{ .r = 1, .g = 2, .b = 3 };
    cfg.decoration.strikethrough_color = .{ .r = 4, .g = 5, .b = 6 };
    cfg.hyperlink.underline = .hover;
    cfg.hyperlink.underline_color = .{ .r = 7, .g = 8, .b = 9 };

    const option = view_options.decoration(&cfg);
    try testing.expect(!option.skip_ink.enabled);
    try testing.expectEqual(decoration_section.Order.under_text, option.order);
    try testing.expectEqual(@as(f32, 0.5), option.alpha);
    try testing.expectEqual(@as(f32, 2), option.underline.offset);
    try testing.expectEqual(@as(f32, 3), option.double_gap.?);
    try testing.expectEqual(decoration_section.Phase.run, option.phase);
    try testing.expectEqual([3]u8{ 1, 2, 3 }, option.color.underline.?);
    try testing.expectEqual([3]u8{ 4, 5, 6 }, option.color.strikethrough.?);
    try testing.expectEqual(@as(?[3]u8, null), option.color.overline);
    try testing.expectEqual(hyperlink.UnderlineVisibility.hover, option.link.underline);
    try testing.expectEqual([3]u8{ 7, 8, 9 }, option.link.color.?);
}
