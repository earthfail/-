const std = @import("std");
const ArrayList = std.ArrayList;
const HashMap = std.AutoHashMap;
const Allocator = std.mem.Allocator;

const assert = struct {
    fn assert(_: bool) void {}
    // const assert = std.debug.assert;
}.assert;
const fs = std.fs;
const Io = std.Io;
const log = std.log.scoped(.stats);

const post_cleanup: bool = true;

pub fn main(init: std.process.Init.Minimal) !void {
    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_allocator.allocator();
    defer if (true) {
        const status = debug_allocator.deinit();
        if (status == .leak) {
            @panic("there was a leak. call Peach (gender equality ama right?)");
        }
    };

    var threaded: std.Io.Threaded = .init(gpa, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    defer threaded.deinit();
    const io = threaded.io();

    return juicyMain(gpa, io, init.args);
}

// use zig 0.16 (master branch because now its in development)
// taken from <https://codeberg.org/andrewrk/async-io-examples>
fn juicyMain(gpa: Allocator, io: std.Io, args: std.process.Args) !void {
    var arena_allocator = std.heap.ArenaAllocator.init(gpa);
    defer arena_allocator.deinit();
    const arena = arena_allocator.allocator();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    var args_slice = try args.toSlice(arena);
    defer if (post_cleanup) arena.free(args_slice);
    const command_name = args_slice[0];
    const arguments = args_slice[1..];
    try stdout.print("Salam\n", .{});
    if (arguments.len == 0) {
        try stdout.print(
            \\{s} <list of c files>
            \\  print aggregate statistics about the files
            \\
            \\
        , .{command_name});
        stdout.flush() catch {};
    } else {
        try stdout.print("Arguments:", .{});
        for (arguments) |a| {
            try stdout.print(" {s}", .{a});
        }
        try stdout.print("\n", .{});
        stdout.flush() catch {};
    }

    var max_depth: usize = 0;
    const files = try gpa.alloc(Io.File, arguments.len);
    var file_count: usize = 0;
    defer if (post_cleanup) {
        for (files[0..file_count]) |f| {
            f.close(io);
        }
        gpa.free(files);
    };
    const file_reader_buff: []u8 = try gpa.alloc(u8, 1024);
    defer gpa.free(file_reader_buff);

    for (arguments) |file_name| {
        var file = Io.Dir.cwd().openFile(io, file_name, .{ .mode = .read_only }) catch |err| switch (err) {
            error.FileNotFound => {
                log.warn("File |{s}| not found", .{file_name});
                continue;
            },
            else => break,
        };

        var file_reader = file.reader(io, file_reader_buff);
        const reader = &file_reader.interface;
        const m_depth = try parseForMaxDepth(reader);
        max_depth = @max(max_depth, m_depth);
        files[file_count] = file;
        file_count += 1;
    }

    var stats: Statistics = .{
        .block_per_semicolon = .init(gpa),
        // .block_per_total_semicolon = .init(gpa),
        .semicolon_per_depth = try .initCapacity(gpa, max_depth + 1),
        .block_per_depth = try .initCapacity(gpa, max_depth + 1),
    };
    defer stats.deinit(gpa);

    stats.semicolon_per_depth.appendNTimesAssumeCapacity(0, max_depth + 1);
    stats.block_per_depth.appendNTimesAssumeCapacity(0, max_depth + 1);

    var stack: ArrayList(u32) = try .initCapacity(gpa, max_depth + 1);
    stack.appendNTimesAssumeCapacity(0, max_depth + 1);
    defer stack.deinit(gpa);

    for (files[0..file_count]) |file| {
        var file_reader = file.reader(io, file_reader_buff);
        const reader = &file_reader.interface;
        aggregateStatistics(stack, gpa, reader, &stats) catch |err| switch (err) {
            error.ParenMismatch, error.EndOfStream => {
                var file_name_buff: [512]u8 = undefined;
                const name_len = try file.realPath(io, &file_name_buff);
                log.warn("File: |{s}| failed partial parsing {}", .{ file_name_buff[0..name_len], err });
            },
            error.ReadFailed => {},
            error.OutOfMemory => {
                var file_name_buff: [512]u8 = undefined;
                const name_len = try file.realPath(io, &file_name_buff);
                log.err("Out of memory after file |{s}|", .{file_name_buff[0..name_len]});
                printStats(stdout, stats);
                return;
            },
        };
    }
    printStats(stdout, stats);
}

const Statistics = struct {
    // blocks start with `{` and end with `}' and this measures the number of statements per block.
    block_per_semicolon: HashMap(u32, u32), // there shouldn't be more that -1+2^32 statements per block
    // this measures how nested the code is
    semicolon_per_depth: ArrayList(u32),
    block_per_depth: ArrayList(u32),

    pub fn deinit(stats: *Statistics, gpa: Allocator) void {
        stats.block_per_semicolon.deinit();
        stats.semicolon_per_depth.deinit(gpa);
        stats.block_per_depth.deinit(gpa);
    }
};

pub fn parseForMaxDepth(reader: *Io.Reader) !usize {
    var max_depth: isize = 0;
    var depth: isize = 0;
    var state: enum { code, comment, long_comment, string } = .code;
    while (reader.takeByte()) |byte| {
        switch (state) {
            .code => {
                depth += @intFromBool('{' == byte);
                depth -= @intFromBool('}' == byte);
                max_depth = @max(depth, max_depth);

                switch (byte) {
                    '/' => {
                        state = .comment;
                        if (reader.peekByte()) |b2| {
                            if ('*' == b2) {
                                state = .long_comment;
                                reader.toss(1);
                            } else if ('/' == b2) {
                                state = .comment;
                                reader.toss(1);
                            }
                        } else |err| return err;
                    },
                    '"' => {
                        state = .string;
                    },
                    else => {},
                }
            },
            .comment => {
                if ('\n' == byte) {
                    state = .code;
                }
            },
            .long_comment => {
                if ('*' == byte) {
                    if (reader.peekByte()) |b2| {
                        if ('/' == b2) {
                            state = .code;
                            reader.toss(1);
                        }
                    } else |err| if (err != error.EndOfStream) return err else {
                        // finished the comment by ending the file
                        state = .code;
                    }
                }
            },
            .string => {
                if ('\\' == byte) {
                    _ = try reader.discard(.limited(1));
                } else if ('"' == byte) {
                    state = .code;
                }
            },
        }
    } else |err| {
        if (err != Io.Reader.Error.EndOfStream) {
            return err;
        }
    }
    if (depth != 0) return error.ParenMismatch2;
    return @intCast(max_depth);
}

const AggregateError = error{ParenMismatch} || Allocator.Error || Io.Reader.Error;
pub fn aggregateStatistics(stack: ArrayList(u32), gpa: Allocator, reader: *Io.Reader, statistics: *Statistics) AggregateError!void {
    // const delimiters = [_]u8{'/', '{','('};
    stack.items[0] = 0;
    var depth: usize = 0;
    var state: enum { code, comment, long_comment, string } = .code;

    // comments end either with '\n' or if it is /* comment then
    // it ends with */
    // blocks start with '{' and end with a matching '}

    // NOTE(2026-01-05T16:39:11+02:00): The loop can be vectorized
    while (reader.takeByte()) |byte| {
        switch (state) {
            .code => {
                stack.items[depth] += @intFromBool(';' == byte);

                if ('}' == byte) {
                    if (false and depth == 0) return error.ParenMismatch;
                    const semicolons = stack.items[depth];

                    try updateStats(depth, semicolons, statistics);

                    depth -= 1;
                } else if ('{' == byte) {
                    depth += 1;
                    if (false and depth == stack.items.len) {
                        // _ = try stack.addOne(tmp);
                    }
                    if (false and depth == statistics.semicolon_per_depth.items.len) {
                        const res1 = try statistics.semicolon_per_depth.addOne(gpa);
                        res1.* = 0;
                        const res2 = try statistics.block_per_depth.addOne(gpa);
                        res2.* = 0;
                    }
                    statistics.semicolon_per_depth.items[depth] = 0;
                    statistics.block_per_depth.items[depth] = 0;
                    stack.items[depth] = 0;
                }

                switch (byte) {
                    '/' => {
                        state = .comment;
                        if (reader.peekByte()) |b2| {
                            if ('*' == b2) {
                                state = .long_comment;
                                reader.toss(1);
                            } else if ('/' == b2) {
                                state = .comment;
                                reader.toss(1);
                            }
                        } else |err| return err;
                    },
                    '"' => {
                        state = .string;
                    },
                    else => {},
                }
            },
            .comment => {
                if ('\n' == byte) {
                    state = .code;
                }
            },
            .long_comment => {
                if ('*' == byte) {
                    if (reader.peekByte()) |b2| {
                        if ('/' == b2) {
                            state = .code;
                            reader.toss(1);
                        }
                    } else |err| if (err != error.EndOfStream) return err else {
                        // finished the comment by ending the file
                        state = .code;
                    }
                }
            },
            .string => {
                if ('\\' == byte) {
                    _ = try reader.discard(.limited(1));
                } else if ('"' == byte) {
                    state = .code;
                }
            },
        }
    } else |err| {
        if (err != Io.Reader.Error.EndOfStream) {
            return err;
        }
    }

    assert(state == .code);
    assert(depth == 0);
    try updateStats(depth, stack.items[0], statistics);
}

fn updateStats(depth: usize, semicolons: u32, statistics: *Statistics) !void {
    const res = try statistics.block_per_semicolon.getOrPut(semicolons);
    if (!res.found_existing) {
        res.value_ptr.* = 0;
    }
    res.value_ptr.* += 1;

    statistics.semicolon_per_depth.items[depth] += semicolons;
    statistics.block_per_depth.items[depth] += 1;
}

fn printStats(writer: *Io.Writer, stats: Statistics) void {
    printStatsBasic(writer, stats);
}
fn printStatsBasic(writer: *Io.Writer, stats: Statistics) void {
    const print = struct {
        fn print(w: *Io.Writer, comptime fmt: []const u8, args: anytype) void {
            w.print(fmt, args) catch {};
        }
    }.print;

    const sum_count_max = sumCountMaxSemicolons(stats);

    const average_semicolons: f64 = @as(f64, @floatFromInt(sum_count_max.semicolons)) / @as(f64, @floatFromInt(sum_count_max.block_count));

    const count_semicolons2: u32 = countSemicolons2(stats);
    const half_semicolon_percentile: u32 = medianDepth(stats);

    const max_depth: u32 = maxDepth(stats);
    const block_count2 = countBlocks2(stats);

    assert(count_semicolons2 == sum_count_max.semicolons);
    assert(block_count2 == sum_count_max.block_count);

    print(writer, "total semicolons: {}, max per block {d}\n", .{ sum_count_max.semicolons, sum_count_max.max_block });
    print(writer, "max block depth is {}\n", .{max_depth});
    print(writer, "50% of all semicolons are in depth {} or less\n", .{half_semicolon_percentile});
    print(writer, "average per block {d:.3}\n", .{average_semicolons});

    writer.flush() catch {};
}

const SumCountMaxSemicolonsResult = struct {
    semicolons: u32 = 0,
    block_count: u32 = 0,
    max_block: u32 = 0,
};

fn sumCountMaxSemicolons(stats: Statistics) SumCountMaxSemicolonsResult {
    var res: SumCountMaxSemicolonsResult = .{};
    var it = stats.block_per_semicolon.iterator();
    while (it.next()) |bl_sc| {
        res.semicolons += bl_sc.key_ptr.* * bl_sc.value_ptr.*;
        res.block_count += bl_sc.value_ptr.*;
        res.max_block = @max(res.max_block, bl_sc.value_ptr.*);

        assert(bl_sc.value_ptr.* != 0);
    }
    return res;
}

fn countBlocks2(stats: Statistics) u32 {
    var block_count: u32 = 0;
    for (stats.block_per_depth.items) |block| {
        block_count += block;
    }
    return block_count;
}

fn countSemicolons2(stats: Statistics) u32 {
    var count: u32 = 0;
    for (stats.semicolon_per_depth.items) |semicolon| {
        count += semicolon;
    }
    return count;
}

// depth where half of semicolons are shallower than it
fn medianDepth(stats: Statistics) u32 {
    return percentileDepth(stats, 0.5);
}
fn percentileDepth(stats: Statistics, percentile: f32) u32 {
    var d: u32 = 0;
    var count: u32 = 0;
    const threshold: f32 = @as(f32, @floatFromInt(countSemicolons2(stats))) * percentile;
    for (stats.semicolon_per_depth.items, 0..) |semicolons, depth| {
        count += semicolons;
        if (@as(f32, @floatFromInt(count)) >= threshold) {
            d = @intCast(depth);
            break;
        }
    }
    return d;
}
fn maxDepth(stats: Statistics) u32 {
    if (false) {
        var max_depth: u32 = 0;
        for (stats.block_per_depth.items, 0..) |block, depth| {
            if (block != 0) {
                max_depth = @intCast(depth);
            } else {
                log.warn("depth {} has zero blocks", .{depth});
            }
        }
        return max_depth;
    }
    assert(stats.block_per_depth.items.len != 0);
    return @as(u32, @intCast(stats.block_per_depth.items.len - 1));
}

// tests by shell
// ./statements_hist <(echo "1+1;")
// ./statements_hist <(echo "{{1;} 2; 3; {4;5;6;} 7;}{8;}")
// ./statements_hist <(echo "{{{{{{{{{{}}}}}}}}}}")

// pub fn main() !void {
//     const version = comptime try std.SemanticVersion.parse(@import("builtin").zig_version_string);
//     if (version.minor == 16) {
//         // try ioMain();
//         try syncMain();
//     } else {
//         try syncMain();
//     }
// }
