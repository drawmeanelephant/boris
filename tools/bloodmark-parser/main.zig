const std = @import("std");
const parser = @import("parser.zig");

/// Reads complete source bytes on stdin and writes exactly one UTF-8 JSON
/// projection or diagnostic value to stdout. Arguments are ignored so the
/// binary can be passed directly to the parser-contract runners.
pub fn main(init: std.process.Init) u8 {
    const allocator = init.arena.allocator();

    var input: std.ArrayList(u8) = .empty;
    var total: usize = 0;
    var exceeded = false;
    var chunk: [64 * 1024]u8 = undefined;
    var stdin_buffer: [64 * 1024]u8 = undefined;
    var reader = std.Io.File.stdin().reader(init.io, &stdin_buffer);
    while (true) {
        const count = reader.interface.readSliceShort(&chunk) catch |err| {
            std.debug.print("bloodmark-parser: read failed: {s}\n", .{@errorName(err)});
            return 2;
        };
        if (count == 0) break;
        total += count;
        if (!exceeded) {
            if (total > parser.max_input_bytes) {
                exceeded = true;
                input.clearRetainingCapacity();
            } else {
                input.appendSlice(allocator, chunk[0..count]) catch {
                    std.debug.print("bloodmark-parser: out of memory\n", .{});
                    return 2;
                };
            }
        }
    }

    var output: std.ArrayList(u8) = .empty;
    if (exceeded) {
        parser.writeOversizeDiagnostic(allocator, &output, total) catch {
            std.debug.print("bloodmark-parser: out of memory\n", .{});
            return 2;
        };
    } else {
        const result = parser.parse(allocator, input.items) catch {
            std.debug.print("bloodmark-parser: out of memory\n", .{});
            return 2;
        };
        parser.writeResult(allocator, &output, input.items, result) catch {
            std.debug.print("bloodmark-parser: out of memory\n", .{});
            return 2;
        };
    }

    var stdout_buffer: [64 * 1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    stdout_writer.interface.writeAll(output.items) catch |err| {
        std.debug.print("bloodmark-parser: write failed: {s}\n", .{@errorName(err)});
        return 2;
    };
    stdout_writer.interface.flush() catch |err| {
        std.debug.print("bloodmark-parser: flush failed: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}
