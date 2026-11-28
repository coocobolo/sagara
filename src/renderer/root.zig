const std = @import("std");

pub const Atlas = @import("Atlas.zig").Atlas;

pub const frame = @import("Frame.zig");

pub const Renderer = @import("renderer.zig").Renderer;
pub const Cell = @import("Cell.zig").Cell;
pub const Option = @import("renderer.zig").Option;
pub const Scrollbar = @import("Scrollbar.zig").Scrollbar;
pub const Cursor = @import("Cursor.zig").Cursor;
pub const Background = @import("Background.zig").Background;
pub const Blur = @import("Blur.zig").Blur;
pub const Decoration = @import("Decoration.zig").Decoration;
pub const Selection = @import("Selection.zig").Selection;
pub const Dimension = @import("../dimension.zig").Dimension;
pub const DirtyFlags = @import("dirty.zig").DirtyFlags;
pub const KitPainter = @import("KitPainter.zig").KitPainter;
pub const AsciiOverlay = @import("AsciiOverlay.zig").AsciiOverlay;
pub const view_options = @import("view_options.zig");

test {
    _ = @import("ascii_overlay_test.zig");
    _ = @import("atlas_test.zig");
    _ = @import("decoration_test.zig");
    _ = @import("frame_test.zig");
    _ = @import("kit_painter_test.zig");
    _ = @import("scrollbar_test.zig");
    _ = @import("view_options_test.zig");
    _ = @import("selection_test.zig");
    _ = @import("shader_test.zig");
    std.testing.refAllDecls(@This());
}
