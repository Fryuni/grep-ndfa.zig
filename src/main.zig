const std = @import("std");
const Pattern = @import("./pattern.zig");

const stdin = std.fs.File.stdin();
const stdout = std.fs.File.stdout();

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

    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.print("Memory utilization: {}", .{gpa.deinit()});
    const alloc = gpa.allocator();

    var pattern = Pattern.parse(alloc, args[2]) catch |err| {
        std.debug.print("Failed to parse pattern: {any}\n", .{err});
        std.process.exit(1);
    };
    defer pattern.deinit(alloc);

    var input_buffer: [1024]u8 = undefined;
    var inputR = stdin.readerStreaming(&input_buffer);
    const input = &inputR.interface;

    var output_buffer: [1024]u8 = undefined;
    var outW = stdout.writerStreaming(&output_buffer);
    const out = &outW.interface;

    var foundSomething = false;

    while (true) {
        const line = input.takeDelimiterExclusive('\n') catch |err| {
            switch (err) {
                error.EndOfStream => break,
                else => return err,
            }
        };

        if (pattern.matchStr(line)) {
            foundSomething = true;
            try out.writeAll(line);
            try out.writeByte('\n');
        }
    }

    try out.flush();

    if (!foundSomething) {
        std.process.exit(1);
    }

    std.process.exit(0);
}

test "all tests in MyModule" {
    std.testing.refAllDeclsRecursive(Pattern);
}
