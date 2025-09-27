const std = @import("std");
var stdin = std.fs.File.stdin().readerStreaming(&.{});

fn matchPattern(input_line: []const u8, pattern: []const u8) bool {
    if (pattern.len == 1) {
        return std.mem.indexOf(u8, input_line, pattern) != null;
    } else {
        @panic("Unhandled pattern");
    }
}

pub fn main() !void {
    var args: [3][:0]const u8 = undefined;
    var argsI = std.process.args();

    for (0..args.len) |i| {
        args[i] = argsI.next() orelse {
            std.debug.print("Expected at least three arguments\n", .{});
            std.process.exit(1);
        };
    }

    if (!std.mem.eql(u8, args[1], "-E")) {
        std.debug.print("Expected first argument to be '-E'\n", .{});
        std.process.exit(1);
    }

    var input_buffer: [1024]u8 = undefined;
    const input_len = try stdin.read(&input_buffer);
    const input_slice = input_buffer[0..input_len];

    const pattern = args[2];
    if (matchPattern(input_slice, pattern)) {
        std.process.exit(0);
    } else {
        std.process.exit(1);
    }
}
