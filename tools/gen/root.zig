//! The table generators are executables, not a library; this root only
//! registers the tests for the helpers they share.

test {
    _ = @import("charset_pages_test.zig");
    _ = @import("emit_test.zig");
    _ = @import("ucd_test.zig");
    _ = @import("wayland_proto_test.zig");
}
