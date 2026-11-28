//! Pure OSC 8 hyperlink activation decisions. No I/O, no process spawning.
//! The scheme allowlist is the security boundary before an external opener
//! runs on bytes that came from a pty (ADR 0012).

const std = @import("std");
const builtin = @import("builtin");

const Hyperlink = @import("config/hyperlink.zig").Hyperlink;

/// Whether the link context menu may be shown. Kept beside the opener policy
/// so hover, menu and opening all follow the same enable switch.
pub fn menuEnabled(option: Hyperlink) bool {
    return option.enabled;
}

/// The link ID under `(row, col)` when Ctrl is held, or 0 otherwise. Works in
/// both screen buffers; selection and mouse reporting decide separately.
pub fn clickLinkId(frame: anytype, row: usize, col: usize, ctrl: bool) u16 {
    if (!ctrl) return 0;
    return frame.styleOf(frame.cellAt(row, col)).linkId();
}

/// The command that would open `uri`, or null when the link must be ignored.
/// Scheme names compare case-insensitively; the rest of the URI keeps its case
/// because file paths are case-sensitive.
pub fn openCommand(uri: []const u8, option: Hyperlink) ?[]const u8 {
    if (!option.enabled) return null;
    const colon = std.mem.findScalar(u8, uri, ':') orelse return null;
    const Scheme = @import("config/hyperlink.zig").Scheme;
    const name = uri[0..colon];
    var scheme: ?Scheme = null;
    inline for (@typeInfo(Scheme).@"enum".fields) |field| {
        if (std.ascii.eqlIgnoreCase(name, field.name)) {
            scheme = @enumFromInt(field.value);
            break;
        }
    }
    const selected = scheme orelse return null;
    if (!option.schemes.contains(selected)) return null;

    return if (option.open_command.len == 0)
        (if (builtin.os.tag == .macos) "open" else "xdg-open")
    else
        option.open_command;
}
