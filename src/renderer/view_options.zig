//! Pure mappings from configuration visual sections to renderer option structs.
//! Owns no OpenGL state, window handles, or I/O.

const Config = @import("../config/Config.zig");
const Cursor = @import("Cursor.zig");
const Decoration = @import("Decoration.zig");
const Scrollbar = @import("Scrollbar.zig");
const Selection = @import("Selection.zig");

/// Maps `Config.Selection` into `Selection.Option`.
pub fn selection(sel: Config.Selection) Selection.Option {
    var out: Selection.Option = .default;
    out.fill_color[3] = sel.opacity;
    out.border_color = sel.border_color.toNormalizedRgba(sel.border_opacity);
    out.border_width = sel.border_width;
    out.border_style = sel.border_style;
    out.radius = sel.radius;
    out.blur_radius = sel.blur_radius;
    return out;
}

/// Maps `Config.Cursor` into `Cursor.Option`.
pub fn cursor(cur: Config.Cursor) Cursor.Option {
    return .{
        .radius = cur.radius,
        .underline_frac = cur.underline_thickness,
        .bar_frac = cur.beam_thickness,
        .bar_offset_y = cur.underline_position,
        .alpha = cur.opacity,
        .hollow_border_width = cur.hollow_border_width,
    };
}

/// Maps `Config.Scrollbar` into `Scrollbar.Option`.
pub fn scrollbar(sb: Config.Scrollbar) Scrollbar.Option {
    var out: Scrollbar.Option = .default;
    out.width = sb.width;
    out.hover_width = sb.hover_width;
    out.gap = sb.gap;
    out.min_thumb_height = sb.min_thumb_height;
    out.radius = sb.radius;
    out.lerp_speed = sb.animation_speed;
    out.auto_hide = sb.auto_hide;
    out.auto_hide_alpha = sb.auto_hide_opacity;
    out.track_color = sb.track_color.toNormalizedRgba(sb.track_opacity);
    out.thumb_color = sb.thumb_color.toNormalizedRgba(sb.thumb_opacity);
    out.thumb_hover_color = sb.thumb_hover_color.toNormalizedRgba(sb.thumb_hover_opacity);
    return out;
}

/// Maps `[decoration]` and `[hyperlink]` into the one `Decoration.Option`
/// shared by the frame builder and the renderer (ADR 0014, 0017).
pub fn decoration(config: *const Config) Decoration.Option {
    const opt = config.decoration;
    const link = config.hyperlink;
    return .{
        .underline = .{
            .offset = opt.underline_offset_px,
            .thickness = opt.underline_thickness_px,
            .thickness_scale = opt.underline_thickness_scale,
        },
        .double_gap = opt.double_gap_px,
        .curly = .{
            .amplitude = opt.curly_amplitude_px,
            .wavelength = opt.curly_wavelength_px,
        },
        .dotted = .{
            .length = opt.dot_length_px,
            .gap = opt.dot_gap_px,
        },
        .dashed = .{
            .length = opt.dash_length_px,
            .gap = opt.dash_gap_px,
        },
        .phase = opt.phase,
        .skip_ink = .{
            .enabled = opt.skip_ink,
            .styles = opt.skip_ink_styles,
            .threshold = opt.skip_ink_threshold,
            .gap = opt.skip_ink_gap_px,
            .min_segment = opt.skip_ink_min_segment_px,
        },
        .order = opt.order,
        .alpha = opt.alpha,
        .dim = opt.dim,
        .blink = opt.blink,
        .strikethrough = .{
            .offset = opt.strikethrough_offset_px,
            .thickness = opt.strikethrough_thickness_px,
        },
        .overline = .{
            .offset = opt.overline_offset_px,
            .thickness = opt.overline_thickness_px,
        },
        .color = .{
            .underline = if (opt.underline_color) |c| c.toArray() else null,
            .strikethrough = if (opt.strikethrough_color) |c| c.toArray() else null,
            .overline = if (opt.overline_color) |c| c.toArray() else null,
        },
        .link = .{
            .underline = link.underline,
            .style = @enumFromInt(@intFromEnum(link.underline_style)),
            .color = if (link.underline_color) |c| c.toArray() else null,
        },
    };
}
