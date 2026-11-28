//! Per-screen table of OSC 8 link URIs (ADR 0012).
//!
//! A `Style` holds a `UrlTable.Id` so links travel with their text and are
//! reclaimed with unused styles. The table owns its URIs; 0 means no link.

const std = @import("std");
const Allocator = std.mem.Allocator;

const UrlTable = @This();

pub const capacity = 1024;
/// Longer URIs are dropped whole, never truncated.
pub const max_len = 1024;
pub const Id = u16;
/// URL IDs are 1..capacity, so the bit set needs room for `capacity` itself.
pub const InUse = std.StaticBitSet(capacity + 1);
/// Full-table misses between sweeps, mirroring `Style.Table.sweep_gap`.
pub const sweep_gap = capacity / 8;

gpa: Allocator,
/// Owned URI copies by ID minus one. A null slot is free.
entries: [capacity]?[]u8 = @splat(null),
/// Bumped when the contents change, so frame snapshots only recopy on change.
generation: u32 = 0,
/// Full-table misses since the last sweep; starts at `sweep_gap` so the
/// first full table sweeps at once, as `Style.Table` does.
misses: u32 = sweep_gap,

comptime {
    std.debug.assert(capacity <= std.math.maxInt(Id));
}

pub fn init(gpa: Allocator) UrlTable {
    return .{ .gpa = gpa };
}

/// Frees every URI and clears the table, leaving it usable.
pub fn deinit(self: *UrlTable) void {
    for (&self.entries) |*entry| {
        if (entry.*) |url| self.gpa.free(url);
        entry.* = null;
    }
    self.generation +%= 1;
    self.misses = sweep_gap;
}

/// Makes the next full-table miss sweep at once instead of waiting for
/// `sweep_gap` misses. The owner calls it after dropping content.
pub fn requestSweep(self: *UrlTable) void {
    self.misses = @max(self.misses, sweep_gap);
}

/// Whether a full table should be swept now: true once `sweep_gap` misses
/// have accumulated since the last sweep.
pub fn sweepDue(self: *const UrlTable) bool {
    return self.misses >= sweep_gap;
}

/// Frees every URI. Used by RIS and screen resets.
pub fn reset(self: *UrlTable) void {
    self.deinit();
}

/// The ID of `url`, adding it when new. Null when the table is full.
pub fn intern(self: *UrlTable, url: []const u8) ?Id {
    if (url.len == 0 or url.len > max_len) return null;
    for (self.entries, 0..) |entry, i| {
        if (entry) |existing| {
            if (std.mem.eql(u8, existing, url)) return @intCast(i + 1);
        }
    }
    for (&self.entries, 0..) |*entry, i| {
        if (entry.* == null) {
            const owned = self.gpa.dupe(u8, url) catch return null;
            entry.* = owned;
            self.generation +%= 1;
            return @intCast(i + 1);
        }
    }
    self.misses +%= 1;
    return null;
}

/// The URI stored under `id`, or null for "no link" or an invalid ID.
pub fn get(self: *const UrlTable, id: Id) ?[]const u8 {
    if (id == 0 or id > capacity) return null;
    return self.entries[id - 1];
}

/// Frees every URI whose ID is not in `in_use`. Call with the same mark pass
/// that collects the style IDs in use.
pub fn sweep(self: *UrlTable, in_use: *const InUse) void {
    for (&self.entries, 0..) |*entry, i| {
        if (entry.*) |url| {
            if (!in_use.isSet(i + 1)) {
                self.gpa.free(url);
                entry.* = null;
                self.generation +%= 1;
            }
        }
    }
    self.misses = 0;
}
