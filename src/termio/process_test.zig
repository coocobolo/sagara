const std = @import("std");
const testing = std.testing;
const posix = std.posix;

const process = @import("process.zig");
const SpawnFailure = @import("pty.zig").SpawnFailure;

test "process.defaultShell: $SHELL, then the passwd shell, then /bin/sh" {
    try testing.expectEqualStrings("/bin/zsh", process.defaultShell("/bin/zsh", "/bin/bash"));
    try testing.expectEqualStrings("/bin/bash", process.defaultShell(null, "/bin/bash"));
    try testing.expectEqualStrings("/bin/bash", process.defaultShell("zsh", "/bin/bash"));
    try testing.expectEqualStrings("/bin/bash", process.defaultShell("", "/bin/bash"));
    try testing.expectEqualStrings("/bin/sh", process.defaultShell(null, null));
    try testing.expectEqualStrings("/bin/sh", process.defaultShell("", ""));
}

test "process.spawnShell: a missing program or directory fails to spawn, the defaults start" {
    const gpa = testing.allocator;
    const io = testing.io;
    const envp: [*:null]const ?[*:0]const u8 = &.{null};

    var failure: ?SpawnFailure = null;
    try testing.expectError(error.SpawnFailed, process.spawnShell(gpa, io, .{ .program = "/nonexistent/sagara-test-shell" }, "/bin/sh", envp, &failure));
    try testing.expectEqual(.execve, failure.?.stage);
    try testing.expectError(error.SpawnFailed, process.spawnShell(gpa, io, .{ .working_directory = "/nonexistent/sagara-test-dir" }, "/bin/sh", envp, &failure));
    try testing.expectEqual(.chdir, failure.?.stage);

    var pty = try process.spawnShell(gpa, io, .{ .arguments = &.{ "-c", "exit 0" } }, "/bin/sh", envp, &failure);
    pty.close(io);
    try testing.expect(!(process.ShellSpec{ .arguments = &.{"-l"} }).isDefault());
    try testing.expect((process.ShellSpec{}).isDefault());
}

test "process.reapInBackground: reaps a finished child without a zombie" {
    const child = try std.process.spawn(testing.io, .{
        .argv = &.{"true"},
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    const pid = child.id.?;
    try process.reapInBackground(pid);

    // A zombie still answers kill(pid, 0); a reaped child does not.
    var tries: usize = 0;
    while (true) : (tries += 1) {
        posix.kill(pid, @enumFromInt(0)) catch |err| {
            try testing.expectEqual(error.ProcessNotFound, err);
            return;
        };
        if (tries == 200) return error.ChildNotReaped;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    }
}
