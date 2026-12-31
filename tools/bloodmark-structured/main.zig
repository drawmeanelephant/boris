const std = @import("std");
const parser = @import("parser.zig");
const inspect = @import("inspect.zig");

fn readRegularBounded(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    var file = try std.Io.Dir.cwd().openFile(io, path, .{
        .follow_symlinks = false,
        .allow_directory = false,
    });
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.NotRegularFile;
    if (stat.size > parser.max_input_bytes) return error.FileTooBig;
    var reader = file.reader(io, &.{});
    return try reader.interface.allocRemaining(allocator, .limited(parser.max_input_bytes));
}

fn writeStream(file: std.Io.File, io: std.Io, bytes: []const u8) bool {
    var buffer: [64 * 1024]u8 = undefined;
    var writer = file.writer(io, &buffer);
    writer.interface.writeAll(bytes) catch return false;
    writer.interface.flush() catch return false;
    return true;
}

pub fn main(init: std.process.Init) u8 {
    const allocator = init.arena.allocator();
    const args = init.minimal.args.toSlice(allocator) catch {
        std.debug.print("bloodmark-structured: argument parsing failed\n", .{});
        return 2;
    };
    if (args.len < 2) {
        std.debug.print("usage: bloodmark-structured PAGE.bmark [includes/FRAGMENT.bmark ...]\n", .{});
        return 2;
    }

    var units: std.ArrayList(inspect.Unit) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const path = allocator.dupe(u8, args[i]) catch {
            std.debug.print("bloodmark-structured: out of memory\n", .{});
            return 2;
        };
        const bytes = readRegularBounded(allocator, init.io, path) catch |err| {
            std.debug.print("bloodmark-structured: {s}: {s}\n", .{ path, @errorName(err) });
            return 2;
        };
        const parsed = parser.parseFile(allocator, bytes) catch {
            std.debug.print("bloodmark-structured: out of memory\n", .{});
            return 2;
        };
        units.append(allocator, .{ .path = path, .file = parsed }) catch {
            std.debug.print("bloodmark-structured: out of memory\n", .{});
            return 2;
        };
    }

    const result = inspect.inspect(allocator, units.items) catch {
        std.debug.print("bloodmark-structured: out of memory\n", .{});
        return 2;
    };
    if (result.failed) {
        if (!writeStream(std.Io.File.stderr(), init.io, result.output)) return 2;
        return 1;
    }
    if (!writeStream(std.Io.File.stdout(), init.io, result.output)) return 2;
    return 0;
}
