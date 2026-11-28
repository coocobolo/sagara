//! Pure OSC 8 hyperlink activation decisions. No I/O, no process spawning.
//! The scheme allowlist is the security boundary before an external opener
//! runs on bytes that came from a pty (ADR 0012).

const std = @import("std");
const builtin = @import("builtin");

const Hyperlink = @import("config/hyperlink.zig").Hyperlink;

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
