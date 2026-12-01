//! Draws a laid-out UI kit tree (ADR 0009): every box becomes a rounded
//! rectangle and every text a run of glyphs, all in one instanced draw
//! call in the order of the node array, so later nodes cover earlier ones
//! whatever their kind.
//!
//! Glyphs come from a `KitFont` and are packed into the terminal's gray
//! atlas texture through `Atlas.upload`; the painter keeps its own cache of
//! where each one sits, because the atlas's cache is keyed by the terminal's
//! faces. When the atlas is invalidated or the display scale changes, call
//! `clearGlyphs`.
//!
//! Nothing here allocates. A view with more instances than `capacity`, or
//! more distinct non-ASCII glyphs than the cache holds, gets an error and
//! the caller decides; nothing is dropped silently.

/// Paints a laid-out kit tree into the shared glyph atlas.
pub const KitPainter = @This();

const std = @import("std");

const gl = @import("gl.zig");
const Shader = @import("Shader.zig");
const Atlas = @import("Atlas.zig");
const KitFont = @import("../freetype/KitFont.zig");
const Color = @import("../kit/Theme.zig").Color;
const text = @import("../kit/text.zig");
const Tree = @import("../kit/Tree.zig");
const layout = @import("../kit/layout.zig");

const log = std.log.scoped(.kit_painter);

pub const Kind = enum(u32) { box = 0, glyph = 1, arc = 2, dash = 3, coil = 4 };

/// One box or glyph, as the shader reads it (`shaders/kit.vert`).
pub const Instance = extern struct {
    /// x, y, width, height in physical pixels.
    rect: [4]f32,
    /// Box fill or glyph color.
    fill: Color,
    /// Box border color.
    border: Color = .transparent,
    /// Box: corner radius and border width. Glyph: its atlas x and y.
    /// Arc: outer radius, and thickness. A negative thickness is the same
    /// length with round caps.
    params: [2]f32,
    kind: Kind,
    /// Left, top, right and bottom in physical pixels: the shader drops
    /// what falls outside. `no_clip` for none.
    clip: Clip = no_clip,
    /// Arc: start angle and clockwise sweep, in radians. Zero otherwise.
    arc: [2]f32 = .{ 0, 0 },
    /// Rounded-corner clipping box in physical pixels (`no_clip` when none)
    /// and its corner radius in physical pixels (`0` when rectangular only).
    clip_round: Clip = no_clip,
    clip_radius: f32 = 0,
};

comptime {
    if (@sizeOf(Instance) != 64 or @alignOf(Instance) != 4)
        @compileError("KitPainter.Instance stride changed; update VBO layout and shaders/kit.vert");
    var field_sum: usize = 0;
    for (@typeInfo(Instance).@"struct".fields) |field| field_sum += @sizeOf(field.type);
    if (field_sum != @sizeOf(Instance))
        @compileError("KitPainter.Instance has implicit padding; update VBO layout");
    if (@offsetOf(Instance, "rect") != 0 or
        @offsetOf(Instance, "fill") != 16 or
        @offsetOf(Instance, "border") != 20 or
        @offsetOf(Instance, "params") != 24 or
        @offsetOf(Instance, "kind") != 32 or
        @offsetOf(Instance, "clip") != 36 or
        @offsetOf(Instance, "arc") != 44 or
        @offsetOf(Instance, "clip_round") != 52 or
        @offsetOf(Instance, "clip_radius") != 60)
        @compileError("KitPainter.Instance attribute offsets changed; update initInPlace and shaders/kit.vert");
}

pub const Clip = [4]i16;
pub const no_clip: Clip = .{ std.math.minInt(i16), std.math.minInt(i16), std.math.maxInt(i16), std.math.maxInt(i16) };

const ClipMask = struct {
    end: Tree.Index,
    rect: Clip,
    round: Clip,
    radius: f32,
};

/// Clipping boxes nested inside each other that one tree can hold.
pub const clip_depth_max = 8;

/// Most instances one frame can hold: a full settings page of text is a
/// few hundred glyphs.
pub const capacity = 2048;

const style_count = text.Style.count;
/// Distinct glyphs outside ASCII the painter remembers.
const extra_capacity = 256;

const ExtraGlyph = struct {
    style: text.Style,
    codepoint: u21,
    metric: Atlas.Metric,
};

/// Distinct icons, by code point and size, the painter remembers.
const icon_capacity = 32;

const IconGlyph = struct {
    codepoint: u21,
    size: u8,
    metric: Atlas.Metric,
};

pub const Error = error{ OutOfInstances, GlyphCacheFull, ClipTooDeep };

shader: Shader,
vao: gl.GLuint,
vbo: gl.GLuint,

instances: [capacity]Instance = undefined,
len: u32 = 0,

/// Where each ASCII glyph sits in the atlas, per style.
ascii: [style_count][128]?Atlas.Metric = @splat(@splat(null)),
extra: [extra_capacity]ExtraGlyph = undefined,
extra_len: u32 = 0,
icons: [icon_capacity]IconGlyph = undefined,
icons_len: u32 = 0,

/// Needs a current GL context. Prefer `initInPlace` when initializing inside a
/// heap-allocated owner to avoid a ~161 KB stack copy.
pub fn init() Shader.Error!KitPainter {
    var self: KitPainter = undefined;
    try self.initInPlace();
    return self;
}

/// Initializes GL state and glyph caches directly into `self`, avoiding a large
/// stack temporary when owned on the heap. Needs a current GL context; release
/// with `deinit`.
pub fn initInPlace(self: *KitPainter) Shader.Error!void {
    self.shader = try Shader.init(@embedFile("shaders/kit.vert"), @embedFile("shaders/kit.frag"));
    self.vao = 0;
    self.vbo = 0;
    self.instances = undefined;
    self.len = 0;
    self.ascii = @splat(@splat(null));
    self.extra = undefined;
    self.extra_len = 0;
    self.icons = undefined;
    self.icons_len = 0;

    gl.genVertexArrays(1, &self.vao);
    gl.genBuffers(1, &self.vbo);
    gl.bindVertexArray(self.vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, self.vbo);
    gl.bufferData(gl.ARRAY_BUFFER, capacity * @sizeOf(Instance), null, gl.DYNAMIC_DRAW);

    const stride: gl.GLsizei = @sizeOf(Instance);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 4, gl.FLOAT, gl.FALSE, stride, offsetPointer("rect"));
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 4, gl.UNSIGNED_BYTE, gl.TRUE, stride, offsetPointer("fill"));
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 4, gl.UNSIGNED_BYTE, gl.TRUE, stride, offsetPointer("border"));
    gl.enableVertexAttribArray(3);
    gl.vertexAttribPointer(3, 2, gl.FLOAT, gl.FALSE, stride, offsetPointer("params"));
    gl.enableVertexAttribArray(4);
    gl.vertexAttribIPointer(4, 1, gl.UNSIGNED_INT, stride, offsetPointer("kind"));
    gl.enableVertexAttribArray(5);
    gl.vertexAttribIPointer(5, 4, gl.SHORT, stride, offsetPointer("clip"));
    gl.enableVertexAttribArray(6);
    gl.vertexAttribPointer(6, 2, gl.FLOAT, gl.FALSE, stride, offsetPointer("arc"));
    gl.enableVertexAttribArray(7);
    gl.vertexAttribIPointer(7, 4, gl.SHORT, stride, offsetPointer("clip_round"));
    gl.enableVertexAttribArray(8);
    gl.vertexAttribPointer(8, 1, gl.FLOAT, gl.FALSE, stride, offsetPointer("clip_radius"));
    inline for (0..9) |location| gl.vertexAttribDivisor(location, 1);

    gl.bindVertexArray(0);
    gl.bindBuffer(gl.ARRAY_BUFFER, 0);
}

fn offsetPointer(comptime field: []const u8) ?*const anyopaque {
    return @ptrFromInt(@offsetOf(Instance, field));
}

pub fn deinit(self: *KitPainter) void {
    gl.deleteVertexArrays(1, &self.vao);
    gl.deleteBuffers(1, &self.vbo);
    self.shader.deinit();
    self.* = undefined;
}

/// Forgets where glyphs sit. Call after `Atlas.invalidate` and after
/// `KitFont.setScale`: both leave the remembered positions wrong.
pub fn clearGlyphs(self: *KitPainter) void {
    self.ascii = @splat(@splat(null));
    self.extra_len = 0;
    self.icons_len = 0;
}

/// Starts a frame with no instances.
pub fn begin(self: *KitPainter) void {
    self.len = 0;
}

/// Appends the instances of a laid-out `tree`, at the scale of `font`.
/// Trees painted later are drawn on top. What a clipping box
/// (`Box.overflow`) cuts away is dropped by the shader, and an instance
/// it cuts away entirely is not appended.
pub fn paint(self: *KitPainter, tree: *const Tree, font: *KitFont, atlas: *Atlas) Error!void {
    const scale = font.scale;
    // The clipping boxes around the current node: where each one's
    // descendants end, and its cut intersected with those outside it.
    var clips: [clip_depth_max]ClipMask = undefined;
    var depth: usize = 0;
    for (tree.items(), 0..) |*node, node_index| {
        while (depth > 0 and node_index >= clips[depth - 1].end) depth -= 1;
        const clip: ClipMask = if (depth > 0) clips[depth - 1] else .{ .end = 0, .rect = no_clip, .round = no_clip, .radius = 0 };
        if (node.box.overflow == .clip) {
            if (depth == clip_depth_max) return error.ClipTooDeep;
            clips[depth] = narrowClip(clip, node, scale);
            depth += 1;
        }
        switch (node.content) {
            .box => try self.paintBox(node.box, node.rect, 0, scale, clip),
            .border_sweep => |sweep_val| try self.paintBox(node.box, node.rect, sweep_val, scale, clip),
            .dash => |d| {
                if (d.color.a == 0) continue;
                const rect = layout.snap(node.rect, scale);
                if (d.step == 0) {
                    try self.push(.{
                        .rect = pixels(rect),
                        .fill = d.color,
                        .params = .{ 0, 0 },
                        .kind = .box,
                        .clip = clip.rect,
                        .clip_round = clip.round,
                        .clip_radius = clip.radius,
                    });
                    continue;
                }
                const dash_px = @as(f32, @floatFromInt(d.step)) * scale;
                try self.push(.{
                    .rect = pixels(rect),
                    .fill = d.color,
                    .params = .{ dash_px, dash_px },
                    .kind = .dash,
                    .clip = clip.rect,
                    .clip_round = clip.round,
                    .clip_radius = clip.radius,
                });
            },
            .icon => |icon| {
                const metric = self.iconGlyph(icon.codepoint, icon.size, font, atlas) catch |err| switch (err) {
                    error.GlyphCacheFull => return error.GlyphCacheFull,
                    // An icon that cannot be rasterized or packed is left
                    // out; the text beside it still reads.
                    else => {
                        log.warn("icon U+{X:0>4} at {d} px: {t}", .{ icon.codepoint, icon.size, err });
                        continue;
                    },
                };
                if (metric.width == 0 or metric.height == 0) continue;
                // The bitmap centered in the node, on whole pixels.
                const rect = layout.snap(node.rect, scale);
                try self.push(.{
                    .rect = .{
                        @floatFromInt(rect.x + @divFloor(rect.w - @as(i32, metric.width), 2)),
                        @floatFromInt(rect.y + @divFloor(rect.h - @as(i32, metric.height), 2)),
                        @floatFromInt(metric.width),
                        @floatFromInt(metric.height),
                    },
                    .fill = icon.color,
                    .params = .{ @floatFromInt(metric.atlas_x), @floatFromInt(metric.atlas_y) },
                    .kind = .glyph,
                    .clip = clip.rect,
                    .clip_round = clip.round,
                    .clip_radius = clip.radius,
                });
            },
            .arc => |arc| {
                if (!(arc.radius > 0 and arc.thickness > 0 and arc.sweep > 0)) continue;
                if (!std.math.isFinite(arc.radius) or !std.math.isFinite(arc.sweep)) continue;
                var instance = arcInstance(arc, node.rect, scale, clip.rect);
                instance.clip_round = clip.round;
                instance.clip_radius = clip.radius;
                try self.push(instance);
            },
            .coil => |c| {
                if (!(c.thickness > 0 and c.columns >= 2)) continue;
                if (!std.math.isFinite(c.thickness) or !std.math.isFinite(c.fraction)) continue;
                if (c.fill.a == 0 and c.track.a == 0) continue;
                const rect = layout.snap(node.rect, scale);
                if (rect.w <= 0 or rect.h <= 0) continue;
                try self.push(.{
                    .rect = pixels(rect),
                    .fill = c.fill,
                    .border = c.track,
                    .params = .{ c.thickness * scale, @floatFromInt(c.columns) },
                    .kind = .coil,
                    .clip = clip.rect,
                    .arc = .{ std.math.clamp(c.fraction, 0, 1), 0 },
                    .clip_round = clip.round,
                    .clip_radius = clip.radius,
                });
            },
            .text => |t| {
                const line_height: f32 = @floatFromInt(t.style.metrics().line_height);
                for (tree.lines.slice(t.first_line, t.line_count), 0..) |line, index| {
                    const top = (node.rect.y + line_height * @as(f32, @floatFromInt(index))) * scale;
                    const slack = @max(0, node.rect.w - line.width);
                    const offset_x = switch (t.alignment) {
                        .start => 0,
                        .center => slack / 2,
                        .end => slack,
                    };
                    var line_clip = clip;
                    if (t.wrap != .word and (line.width > node.rect.w or (t.wrap == .ellipsis and line.end < t.bytes.len))) {
                        line_clip.rect = intersect(clip.rect, clipOf(layout.snap(node.rect, scale)));
                    }
                    const append_ellipsis = t.wrap == .ellipsis and line.end < t.bytes.len and line.width > 0;
                    try self.paintLine(t.bytes[line.start..line.end], append_ellipsis, t.style, t.figures, t.color, (node.rect.x + offset_x) * scale, @round(top + font.baseline(t.style)), line_clip, font, atlas);
                }
            },
        }
    }
}

fn narrowClip(mask: ClipMask, node: *const Tree.Node, scale: f32) ClipMask {
    const outer = layout.snap(node.rect, scale);
    const rect = intersect(mask.rect, clipOf(outer));
    if (node.box.radius == 0) {
        return .{ .end = node.end, .rect = rect, .round = mask.round, .radius = mask.radius };
    }
    const stroke: i32 = @intCast(if (node.box.border.a == 0) 0 else layout.strokePixels(node.box.border_width, scale));
    const s = @min(stroke, @divFloor(@max(0, @min(outer.w, outer.h)), 2));
    const inner_clip = clipOf(.{ .x = outer.x + s, .y = outer.y + s, .w = outer.w - 2 * s, .h = outer.h - 2 * s });
    const inner_rect = intersect(rect, inner_clip);
    const round = intersect(mask.round, inner_clip);
    const inner_radius = @max(0, @as(f32, @floatFromInt(node.box.radius)) * scale - @as(f32, @floatFromInt(s)));
    const outer_radius: f32 = if (mask.radius > 0) blk: {
        const dx_l: i32 = @max(0, @as(i32, round[0]) - @as(i32, mask.round[0]));
        const dx_r: i32 = @max(0, @as(i32, mask.round[2]) - @as(i32, round[2]));
        const dy_t: i32 = @max(0, @as(i32, round[1]) - @as(i32, mask.round[1]));
        const dy_b: i32 = @max(0, @as(i32, mask.round[3]) - @as(i32, round[3]));
        const corner_inset = @min(
            @min(@max(dx_l, dy_t), @max(dx_r, dy_t)),
            @min(@max(dx_l, dy_b), @max(dx_r, dy_b)),
        );
        break :blk @max(0, mask.radius - @as(f32, @floatFromInt(corner_inset)));
    } else 0;
    return .{
        .end = node.end,
        .rect = inner_rect,
        .round = round,
        .radius = @max(inner_radius, outer_radius),
    };
}

fn clipOf(rect: layout.PixelRect) Clip {
    return .{
        std.math.lossyCast(i16, rect.x),
        std.math.lossyCast(i16, rect.y),
        std.math.lossyCast(i16, rect.x + rect.w),
        std.math.lossyCast(i16, rect.y + rect.h),
    };
}

fn intersect(a: Clip, b: Clip) Clip {
    return .{ @max(a[0], b[0]), @max(a[1], b[1]), @min(a[2], b[2]), @min(a[3], b[3]) };
}

fn paintBox(self: *KitPainter, box: Tree.Box, box_rect: Tree.Rect, border_sweep: u16, scale: f32, clip: ClipMask) Error!void {
    const stroke = if (box.border.a == 0) 0 else layout.strokePixels(box.border_width, scale);
    if (box.fill.a == 0 and stroke == 0) return;
    const rect = layout.snap(box_rect, scale);
    const sweep: f32 = if (border_sweep == 0) 0.0 else @as(f32, @floatFromInt(border_sweep)) / 65535.0;
    try self.push(.{
        .rect = pixels(rect),
        .fill = box.fill,
        .border = box.border,
        .params = .{ @as(f32, @floatFromInt(box.radius)) * scale, @floatFromInt(stroke) },
        .kind = .box,
        .clip = clip.rect,
        .arc = .{ sweep, 0 },
        .clip_round = clip.round,
        .clip_radius = clip.radius,
    });
}

/// The instance for `arc`. The quad is the square around the centre of
/// `rect` (the node's rectangle in logical pixels), of side `2 * radius`
/// in physical pixels, matching where `Tree.hitTest` finds the arc.
/// `clip` is the clipping boxes' cut, as for every other instance.
pub fn arcInstance(arc: Tree.Arc, rect: Tree.Rect, scale: f32, clip: Clip) Instance {
    const center_x = (rect.x + rect.w / 2) * scale;
    const center_y = (rect.y + rect.h / 2) * scale;
    const outer = arc.radius * scale;
    const thick = @min(arc.radius, @max(0, arc.thickness)) * scale;
    return .{
        .rect = .{ center_x - outer, center_y - outer, outer * 2, outer * 2 },
        .fill = arc.fill,
        .params = .{ outer, if (arc.caps == .round) -thick else thick },
        .arc = .{ arc.start, arc.sweep },
        .kind = .arc,
        .clip = clip,
    };
}

fn pixels(rect: layout.PixelRect) [4]f32 {
    return .{ @floatFromInt(rect.x), @floatFromInt(rect.y), @floatFromInt(rect.w), @floatFromInt(rect.h) };
}

fn paintLine(self: *KitPainter, bytes: []const u8, append_ellipsis: bool, style: text.Style, figures: text.Figures, color: Color, left: f32, baseline: f32, clip: ClipMask, font: *KitFont, atlas: *Atlas) Error!void {
    const simple = figures == .proportional and style.metrics().tracking == 0;
    var pen = left;
    var previous: ?u21 = null;
    var codepoints: text.Codepoints = .init(bytes);
    while (codepoints.next()) |codepoint| {
        if (simple) {
            if (previous) |before| pen += font.kern(style, before, codepoint);
            previous = codepoint;
            defer pen += font.advance(style, codepoint);
            try self.paintGlyph(style, codepoint, color, pen, baseline, clip, font, atlas);
        } else {
            const moved = font.step(style, figures, previous, codepoint);
            previous = codepoint;
            pen += moved.before;
            defer pen += moved.after;
            try self.paintGlyph(style, codepoint, color, pen, baseline, clip, font, atlas);
        }
    }
    if (append_ellipsis) {
        if (simple) {
            if (previous) |before| pen += font.kern(style, before, text.ellipsis_codepoint);
        } else {
            pen += font.step(style, figures, previous, text.ellipsis_codepoint).before;
        }
        try self.paintGlyph(style, text.ellipsis_codepoint, color, pen, baseline, clip, font, atlas);
    }
}

fn paintGlyph(self: *KitPainter, style: text.Style, codepoint: u21, color: Color, pen: f32, baseline: f32, clip: ClipMask, font: *KitFont, atlas: *Atlas) Error!void {
    const metric = self.glyph(style, codepoint, font, atlas) catch |err| switch (err) {
        error.GlyphCacheFull => return error.GlyphCacheFull,
        // A glyph that cannot be rasterized or packed leaves a gap of
        // its advance; the text around it still reads.
        else => {
            log.warn("glyph U+{X:0>4} in {t}: {t}", .{ codepoint, style, err });
            return;
        },
    };
    if (metric.width == 0 or metric.height == 0) return;
    try self.push(.{
        // Each glyph sits on a whole pixel: its bitmap was rasterized
        // for one, and a fractional position would blur it.
        .rect = .{
            @round(pen) + @as(f32, @floatFromInt(metric.bearing_x)),
            baseline - @as(f32, @floatFromInt(metric.bearing_y)),
            @floatFromInt(metric.width),
            @floatFromInt(metric.height),
        },
        .fill = color,
        .params = .{ @floatFromInt(metric.atlas_x), @floatFromInt(metric.atlas_y) },
        .kind = .glyph,
        .clip = clip.rect,
        .clip_round = clip.round,
        .clip_radius = clip.radius,
    });
}

/// Appends `instance`, unless its clip cuts it away entirely.
fn push(self: *KitPainter, instance: Instance) error{OutOfInstances}!void {
    const clip = instance.clip;
    const r = instance.rect;
    if (r[0] >= @as(f32, @floatFromInt(clip[2])) or r[1] >= @as(f32, @floatFromInt(clip[3])) or
        r[0] + r[2] <= @as(f32, @floatFromInt(clip[0])) or r[1] + r[3] <= @as(f32, @floatFromInt(clip[1]))) return;
    if (self.len == capacity) return error.OutOfInstances;
    self.instances[self.len] = instance;
    self.len += 1;
}

/// Where `codepoint` in `style` sits in the atlas, rasterizing and packing
/// it on first use.
fn glyph(self: *KitPainter, style: text.Style, codepoint: u21, font: *KitFont, atlas: *Atlas) !Atlas.Metric {
    if (codepoint < 128) {
        const slot = &self.ascii[@intFromEnum(style)][codepoint];
        if (slot.*) |metric| return metric;
        const metric = try atlas.upload(try font.rasterize(style, codepoint));
        slot.* = metric;
        return metric;
    }
    for (self.extra[0..self.extra_len]) |entry| {
        if (entry.codepoint == codepoint and entry.style == style) return entry.metric;
    }
    if (self.extra_len == extra_capacity) return error.GlyphCacheFull;
    const metric = try atlas.upload(try font.rasterize(style, codepoint));
    self.extra[self.extra_len] = .{ .style = style, .codepoint = codepoint, .metric = metric };
    self.extra_len += 1;
    return metric;
}

/// Where the icon `codepoint` at `size` logical pixels sits in the atlas,
/// rasterizing and packing it on first use.
fn iconGlyph(self: *KitPainter, codepoint: u21, size: u8, font: *KitFont, atlas: *Atlas) !Atlas.Metric {
    for (self.icons[0..self.icons_len]) |entry| {
        if (entry.codepoint == codepoint and entry.size == size) return entry.metric;
    }
    if (self.icons_len == icon_capacity) return error.GlyphCacheFull;
    const metric = try atlas.upload(try font.rasterizeIcon(codepoint, size));
    self.icons[self.icons_len] = .{ .codepoint = codepoint, .size = size, .metric = metric };
    self.icons_len += 1;
    return metric;
}

/// Draws the frame's instances into the bound framebuffer, which is
/// `width` by `height` pixels, blending with straight alpha.
pub fn draw(self: *const KitPainter, atlas: *const Atlas, width: f32, height: f32) void {
    if (self.len == 0) return;
    gl.enable(gl.BLEND);
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    gl.bindBuffer(gl.ARRAY_BUFFER, self.vbo);
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, @intCast(@as(usize, self.len) * @sizeOf(Instance)), &self.instances);
    gl.bindBuffer(gl.ARRAY_BUFFER, 0);

    self.shader.use();
    self.shader.set2f("u_fb", width, height);
    self.shader.set2f("u_atlas", @floatFromInt(atlas.width), @floatFromInt(atlas.height));
    self.shader.set1i("u_atlas_gray", 0);
    atlas.bindTextures(gl.TEXTURE0, gl.TEXTURE1);

    gl.bindVertexArray(self.vao);
    gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, @intCast(self.len));
    gl.bindVertexArray(0);
    self.shader.unbind();
}
