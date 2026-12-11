const std = @import("std");
const range = @import("export/range.zig");
const export_job = @import("export_job.zig");

test {
    _ = @import("export/encoder.zig");
    _ = @import("export/range.zig");
    _ = @import("export/hud_layout.zig");
    _ = export_job;
}

test "the GUI job parses the export's own progress lines" {
    var buf: [160]u8 = undefined;
    const line = range.formatProgress(&buf, 1234, 4695, 41.37, 3.1, 1492);
    try std.testing.expectEqual(export_job.Progress{ .frames = 1234, .expected = 4695, .percent = 26 }, export_job.parseProgress(line).?);
    const unknown = range.formatProgress(&buf, 150, 149, 34.97, 2.8, null);
    try std.testing.expectEqual(export_job.Progress{ .frames = 150, .expected = 149, .percent = 99 }, export_job.parseProgress(unknown).?);
}
