//
//    May you do good and not evil.
//    May you find forgiveness for yourself and forgive others.
//    May you share freely, never taking more than you give.
//    May you stand for good principles.
// May we be generation zero to give generations to come the change to be generation 1.
// Adapted from sqlite LICENESE.md , this work is produced under apache 2.0v license.
const std = @import("std");
const Io = std.Io;
const ArrayList = std.ArrayList;
const HashMap = std.AutoArrayHashMapUnmanaged;
const StringHashMap = std.StringHashMapUnmanaged;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const log = std.log.scoped(.gitcheck);
// use <M-s h .> to highlight symbol at point. useful to color different variables
// NO_COLOR=1 ~/bin/zig-current/zig build-exe -lc git_check.zig
const ctime = @cImport(@cInclude("time.h"));

pub const std_options: std.Options = .{
    .log_level = .info,
};
// I did not cache her I promise, I did not. Oh hi mark!
const TimeCache = struct {
    time_format: ?[timestamp_format_len:0]u8 = null,
    cache_filename: []const u8,
    update_file: bool = false,

    const timestamp_format_len = "2023-10-07T06:13".len; // need extra space for '\0'
    const cache_filename_basic = ".cache_gitcheck";

    fn getCurrentTimestampISO8601(io: Io, time_format_buf: [:0]u8) []u8 {
        assert(time_format_buf.len >= timestamp_format_len);
        // const ts: i64 = std.time.timestamp();
        const ts: i64 = Io.Timestamp.now(io, .real).toSeconds();
        // NOTE(2025-10-26T22:13:12+02:00): couldn't get to use gmtime_s on windows because of a problem with linking
        // so we get libc to allocate memory (¯\_(ツ)_/¯). And if you're wondering why I am not freeing memory,
        // this is why.
        // Nobyte exists on purpose. Nobyte has real address. all bytes go back to the kernel. Come watch TV

        // NOTE(2026-04-14T14:18:00+03:00): There is gmtime_r to look at
        const tm: *ctime.tm = ctime.gmtime(&ts);

        const bytes_written = ctime.strftime(
            time_format_buf.ptr,
            timestamp_format_len + 1,
            "%FT%R",
            tm,
        );

        if (bytes_written == 0) {
            assert(false and "first assert didn't catch the bug"); // use tigerstyle bo!

            time_format_buf[0] = 0;
            return time_format_buf[0..1];
        }
        const time_format = time_format_buf[0..bytes_written];

        return time_format;
    }

    fn getLastTimestamp(self: *TimeCache, io: Io) ![timestamp_format_len]u8 {
        if (self.time_format) |tf| {
            return tf;
        }

        log.info("cache file  |{s}|", .{self.cache_filename});
        if (Io.Dir.openFileAbsolute(io, self.cache_filename, .{ .mode = .read_write })) |cache_file| {
            var freader = cache_file.reader(io, &.{});
            const reader = &freader.interface;
            self.time_format = undefined;
            try reader.readSliceAll(&self.time_format.?);
            log.info("past time format: {s}", .{self.time_format.?});
            if (self.update_file) {
                // NOTE(2025-10-26T23:21:12+02:00): validate?
                var new_timestamp_buf: [timestamp_format_len:0]u8 = undefined;
                const new_timestamp = getCurrentTimestampISO8601(io, &new_timestamp_buf);

                var fwriter = cache_file.writer(io, &.{});
                try fwriter.seekTo(0);

                const writer = &fwriter.interface;
                const ts_buff = new_timestamp[0..timestamp_format_len];
                try writer.writeAll(ts_buff);
                try writer.flush();

                log.debug("current time format: {s}", .{ts_buff});
                // don't forget to flush.                       and handle zero byte
                try cache_file.setLength(io, timestamp_format_len);
            }
            cache_file.close(io);

            return self.time_format.?;
        } else |err| switch (err) {
            error.FileNotFound => {
                self.time_format = undefined;
                _ = getCurrentTimestampISO8601(io, &self.time_format.?);

                const cache_file = try Io.Dir.createFileAbsolute(io, self.cache_filename, .{});
                var fwriter = cache_file.writer(io, &.{});
                const writer = &fwriter.interface;
                try writer.writeAll(self.time_format.?[0..timestamp_format_len]);
                try writer.flush();

                try cache_file.setLength(io, timestamp_format_len);
                cache_file.close(io);

                return self.time_format.?;
            },
            else => return err,
        }
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_allocator.allocator();
    defer if (false) {
        const status = debug_allocator.deinit();
        if (status == .leak) {
            @panic("there was a leak. call a plumber");
        }
    };

    var threaded: std.Io.Threaded = .init(gpa, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    defer threaded.deinit();
    const io = threaded.io();
    // try mainEntry();
    // try testLogger();
    return mainEntry(gpa, io, init.args, init.environ);
}

fn mainEntry(gpa: Allocator, io: Io, args: std.process.Args, envs: std.process.Environ) !void {
    const scratch = try gpa.alloc(u8, 1024 * 10);
    defer gpa.free(scratch);

    var args_it = try args.iterateAllocator(gpa);
    defer args_it.deinit();
    _ = args_it.skip();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    if (true) {
        try stdout.print("Salam\r\n", .{});
        stdout.flush() catch {};
    }

    const dir_init_capacity = 1 << 16; // 640KiB is ought to be enough right?

    // andrewk I am waiting for deque that you removed and promised back!
    // var directory_queue: std.Deque(std.fs.Dir) = try .initCapacity(allocator, dir_init_capacity);
    var directory_queue: RingBuffer(std.Io.Dir) = try .initCapacity(gpa, dir_init_capacity);
    defer {
        // if (directory_queue.len != 0) {
        if (!isEmpty(directory_queue)) {
            log.warn("I thought I passed over all directories", .{});

            var it = directory_queue.iterator();
            while (it.next()) |dir| {
                dir.close(io);
            }
        }
        directory_queue.deinit(gpa);
    }
    const cwd = Io.Dir.cwd();
    {
        var i: usize = 0;
        while (args_it.next()) |path| : (i += 1) {
            const top_directory = openDir(io, cwd, path) catch |err| switch (err) {
                error.FileNotFound => {
                    log.warn("Couldn't open the directroy {s}. it doesn't exist", .{path});
                    return;
                },
                else => return err,
            };
            if (false) {
                const dir_name = try dirName(io, top_directory, scratch);
                try log.debug("opened top_directory {s}", .{dir_name});
            }
            try directory_queue.pushBack(gpa, top_directory);
        } else if (i == 0) {
            // I want to petition for oxford dictionary to add directroy as a valid spelling.
            const top_directory = try openDir(io, cwd, ".");
            try directory_queue.pushBack(gpa, top_directory);
        }
    }
    const base_cache_dir = envs.getAlloc(gpa, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableMissing => try cwd.realPathFileAlloc(io, ".", gpa),
        else => return err,
    };
    // var tc = TimeCache{ .update_file = true };
    const cache_filename = try std.fs.path.join(gpa, &[_][]const u8{ base_cache_dir, TimeCache.cache_filename_basic });
    defer gpa.free(cache_filename);
    gpa.free(base_cache_dir);

    const update_file = envs.containsUnemptyConstant("UPDATE_GITCHECK");
    log.info("UPDATE_GITCHECK environoment variable {s}", .{if (update_file) "exists" else "does not exists"});

    var tc: TimeCache = .{ .cache_filename = cache_filename, .update_file = update_file };
    const last_date = try tc.getLastTimestamp(io);

    var dir_name_arena_context = std.heap.ArenaAllocator.init(gpa);
    defer dir_name_arena_context.deinit();
    const dir_arena = dir_name_arena_context.allocator();

    var arena_context = std.heap.ArenaAllocator.init(gpa);
    defer arena_context.deinit();
    const arena = arena_context.allocator();

    const print_all = false;
    const git_dotfile = ".git";
    const default_last_commit: []const u8 = "HEAD~";

    var gitdir_changes: StringHashMap(FilesInsertionsDeletions) = .empty;
    defer gitdir_changes.deinit(gpa);
    // TODO(2025-10-27T12:49:37+02:00): remove duplicates.
    // will never be done unless I am really bored.
    while (directory_queue.front()) |directory| {
        if (directory.access(io, git_dotfile, .{})) {
            const dir_name = try dirName(io, directory.*, scratch);
            log.debug("git-diff: {s}", .{dir_name});

            const last_commit = getLastCommit(arena, io, directory.*, &last_date) catch |err| blk: {
                log.warn("got err while finding last commit dir: {s}, err: {}", .{ dir_name, err });
                break :blk default_last_commit;
            };
            log.debug("last commit: {s}", .{last_commit});
            const stripped_stdout = try executeGitDiff(arena, io, directory.*, last_commit);
            log.debug("\t|{s}|", .{stripped_stdout});

            const files_insertions_deletions = parseGitDiff(stripped_stdout);
            const persistent_dir_name = try dir_arena.dupe(u8, dir_name);
            try gitdir_changes.put(gpa, persistent_dir_name, files_insertions_deletions);

            _ = arena_context.reset(.retain_capacity);
        } else |git_err| switch (git_err) {
            error.FileNotFound => {
                var it = directory.iterate();
                while (it.next(io)) |dir| {
                    if (dir) |d| {
                        switch (d.kind) {
                            .directory => {
                                const d_name = try subdirName(io, directory.*, d.name, scratch);
                                // Don't want to search hidden directory for .git
                                if ('.' != d.name[0]) {
                                    const dir_handle = try openDir(io, directory.*, d.name);
                                    if (print_all) {
                                        std.debug.print("got directroy {s} with fd {}.\n", .{ d_name, dir_handle.fd });
                                    }
                                    try directory_queue.pushBack(gpa, dir_handle);
                                }
                            },
                            else => {},
                        }
                    } else break;
                } else |it_err| switch (it_err) {
                    error.Unexpected => {
                        log.err("encountered an unexpected error. Iterator {any}", .{it});
                    },
                    else => |e| {
                        log.err("encountered error {any}", .{e});
                    },
                }
            },
            else => |e| {
                log.err("failed to find {s} with error {any}", .{ git_dotfile, e });
            },
        }
        directory.close(io);
        _ = directory_queue.popFront();
    }

    const max_dir_len: usize = blk: {
        var l: usize = 0;
        var it = gitdir_changes.keyIterator();
        while (it.next()) |key_ptr| {
            l = @max(l, key_ptr.len);
        }
        break :blk l;
    };
    {
        try stdout.writeAll("directory");
        try stdout.splatByteAll(' ', max_dir_len - "directory".len);
        try stdout.writeAll(" -> files, insertions, deletions\r\n");
        var it = gitdir_changes.iterator();
        while (it.next()) |entry| {
            try stdout.print("{s}", .{entry.key_ptr.*});
            try stdout.splatByteAll(' ', max_dir_len - entry.key_ptr.len);
            try stdout.print(" -> {d}, {d}, {d}\r\n", .{ entry.value_ptr.*[0], entry.value_ptr.*[1], entry.value_ptr.*[2] });
        }
        stdout.flush() catch {};
    }
}

fn getLastCommit(allocator: Allocator, io: Io, dir: Io.Dir, last_date: []const u8) ![]const u8 {
    // this uses the first commit after `last_date`
    const after_date = &.{
        "git",
        "log",
        "--reverse",
        "--no-decorate",
        "--date-order",
        "--pretty=format:%H",
        "--after",
        last_date, //"2023-10-7T06:13",
    };
    // this uses the first commit before `last_date`
    const before_date = &.{
        "git",
        "log",
        "--no-decorate",
        "--date-order",
        "--pretty=format:%H",
        "--before",
        last_date, //"2023-10-7T06:13",
    };
    var result = try std.process.run(allocator, io, .{
        .argv = before_date,
        .cwd = .{ .dir = dir },
    });
    var last_commit = result.stdout[0..skipUntil(result.stdout, '\n')];
    if (last_commit.len == 0) {
        // NOTE(2026-05-20T14:19:04+03:00): This means that there are no commits before last date (new repo)
        //                                  try with commit after
        result = try std.process.run(allocator, io, .{
            .argv = after_date,
            .cwd = .{ .dir = dir },
        });
        last_commit = result.stdout[0..skipUntil(result.stdout, '\n')];
    }
    return try allocator.dupe(u8, last_commit);
}

const FilesInsertionsDeletions = [3]u32;

pub fn parseGitDiff(git_diff: []const u8) FilesInsertionsDeletions {
    var result: FilesInsertionsDeletions = .{0} ** 3;

    var it = std.mem.splitScalar(u8, git_diff, ',');
    for (0..3) |i| {
        if (it.next()) |buf| {
            if (buf.len > 1) {
                const start = buf[1..];
                const j = skipUntil(start, ' ');
                const num = start[0..j];
                result[i] = parseInt(num) catch 0;
            }
        } else break;
    }
    return result;
}

fn executeGitDiff(allocator: Allocator, io: Io, dir: Io.Dir, last_commit_hash: []const u8) ![]const u8 {
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "git", "diff", "--shortstat", last_commit_hash },
        .cwd = .{ .dir = dir },
    });
    const stripped_stdout = std.mem.trimEnd(u8, result.stdout, "\r\n");
    return try allocator.dupe(u8, stripped_stdout);
}

fn parseInt(buf: []const u8) std.fmt.ParseIntError!u32 {
    return try std.fmt.parseInt(u32, buf, 10);
}

fn subdirName(io: Io, d: Io.Dir, subdir: []const u8, scratch: []u8) ![]u8 {
    return scratch[0..try d.realPathFile(io, subdir, scratch)];
}

fn dirName(io: Io, d: Io.Dir, scratch: []u8) ![]u8 {
    return scratch[0..try d.realPath(io, scratch)];
}

fn openDir(io: Io, parent_dir: Io.Dir, sub_dir: []const u8) !Io.Dir {
    return try parent_dir.openDir(io, sub_dir, .{ .iterate = true });
}

pub fn skipUntil(buf: []const u8, char: u8) usize {
    for (0..buf.len) |i| {
        if (buf[i] == char) {
            return i;
        }
    }
    return buf.len;
}

fn RingBuffer(T: type) type {
    return struct {
        buff: []T,
        start: usize = 0,
        end: usize = 0,

        const Self = @This();
        fn initCapacity(allocator: Allocator, len: usize) Allocator.Error!Self {
            const b = try allocator.alloc(T, len);
            return .{
                .buff = b,
            };
        }

        fn empty(self: Self) bool {
            return self.start % self.size2() == self.end;
        }
        fn full(self: Self) bool {
            return (self.start + self.size()) % self.size2() == self.end;
        }

        fn size(self: Self) usize {
            return self.buff.len;
        }
        fn size2(self: Self) usize {
            return 2 * self.size();
        }

        fn front(self: *Self) ?*T {
            if (self.empty()) {
                return null;
            } else {
                return &self.buff[self.start % self.size()];
            }
        }
        fn popFront(self: *Self) ?*T {
            if (self.empty()) {
                return null;
            } else {
                const s = self.start;
                self.start = (self.start + 1) % self.size2();
                return &self.buff[s % self.size()];
            }
        }
        fn pushBack(self: *Self, _: Allocator, d: T) error{Full}!void {
            if (self.full()) {
                return error.Full;
            }
            self.buff[self.end % self.size()] = d;
            self.end = (self.end + 1) % self.size2();
        }

        fn deinit(self: *Self, gpa: Allocator) void {
            gpa.free(self.buff);
        }

        fn iterator(self: *Self) Iterator {
            return .{
                .rb = self,
                .index = self.start,
            };
        }
        const Iterator = struct {
            rb: *Self,
            index: usize,

            fn next(self: *Iterator) ?*T {
                if (self.index == self.rb.end) {
                    return null;
                }
                const d = &self.rb.buff[self.index % self.rb.size()];
                self.index = (self.index + 1) % self.rb.size2();
                return d;
            }
        };
    };
}
// there was a testRingBuffer() but it was a basic one so I removed it to save myself the embarrassment

fn isEmpty(q: anytype) bool {
    return q.empty();
}

const Logger = struct {
    file: std.fs.File,
    file_writer: std.fs.File.Writer,
    buff: [1024]u8 = undefined,

    fn init(io: Io, parent_dir: Io.Dir, filename: []const u8) !Logger {
        var logger: Logger = undefined;
        logger.file = try parent_dir.createFile(io, filename, .{});
        logger.file_writer = logger.file.writer(io, &logger.buff);
        return logger;
    }

    fn writer(self: *Logger) *std.Io.Writer {
        return &self.file_writer.interface;
    }
};

fn testLogger() !void {
    const l: Logger = undefined;
    std.debug.print("{}, {}, {}\r\n", .{
        @sizeOf(@TypeOf(l)),
        @sizeOf(std.fs.File),
        @sizeOf(std.fs.File.Writer),
    });
}

// [^1]: yes I know how to use fancy. I fancy sometimes being.
