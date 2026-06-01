pub fn main(init: std.process.Init.Minimal) !void {
    log.debug("Salam", .{});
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

    // var evented: std.Io.Evented = undefined;
    // evented.init(gpa, .{
    //     .argv0 = .init(init.args),
    //     .environ = init.environ,
    // });
    // defer evented.deinit();
    // const io = evented.io();

    return app(gpa, io, init.args, init.environ);
}

fn app(gpa: Allocator, io: std.Io, args: std.process.Args, envs: std.process.Environ) !void {
    // https://github.com/earthfail/zeal/blob/main/build.zig
    // https://raw.githubusercontent.com/earthfail/zeal/refs/heads/main/build.zig

    // https://github.com/hybridgroup/gocv/blob/release/cmd/counter/main.go
    // https://raw.githubusercontent.com/hybridgroup/gocv/refs/heads/release/cmd/counter/main.go
    var args_it = try args.iterateAllocator(gpa);
    defer args_it.deinit();
    _ = args_it.skip();

    if (args_it.next()) |path| {
        const file_name_pos = std.mem.findLastLinear(u8, path, "/") orelse return error.NoFileName;
        const file_name = path[file_name_pos + 1 ..];

        const github_needle = "//github";
        const github_replace = "//raw.githubusercontent";
        const replace_github_size = std.mem.replacementSize(u8, path, github_needle, github_replace);
        const replace_github_added_size = replace_github_size - path.len;

        const blob_needle = "/blob/";
        const blob_replace = "/refs/heads/";
        const replace_blob_size = std.mem.replacementSize(u8, path, blob_needle, blob_replace);
        const replace_blob_added_size = replace_blob_size - path.len;

        const output_size = path.len + replace_github_added_size + replace_blob_added_size;
        const new_path_buffer = try gpa.alloc(u8, 2 * output_size);
        const temp_path = new_path_buffer[0..output_size];
        const output = new_path_buffer[output_size..];

        const must_be_one = std.mem.replace(u8, path, github_needle, github_replace, temp_path);
        if (must_be_one != 1) {
            log.err("expected to replace one instance of github.com but tried to replace: {}", .{must_be_one});
            return error.MultipleGithub;
        }
        const temp_path_res = temp_path[0..replace_github_size];
        const blob_must_be_one = std.mem.replace(u8, temp_path_res, blob_needle, blob_replace, output);
        if (blob_must_be_one != 1) {
            log.warn("expected to replace /blob/ once but tried to replace more: {}", .{blob_must_be_one});
            if (blob_must_be_one == 0) return error.NoBlob;
        }
        var stdout_buffer: [1024]u8 = undefined;
        var stdout_file_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
        const stdout = &stdout_file_writer.interface;

        try stdout.print("# {s}\n", .{output[0..output_size]});

        const download = envs.containsUnemptyConstant("DOWNLOAD_GITFILE");
        log.info("DOWNLOAD_GITFILE environoment variable {s}", .{if (download) "exists" else "does not exists"});

        // download the file to local directory (cwd)
        const argv = &[_][]const u8{ "curl", "-o", file_name, output };
        {
            const argv2 = try gpa.alloc([]const u8, 2 * argv.len - 1);
            for (argv, 0..) |a, i| {
                argv2[2 * i] = a;
                if (i != argv.len - 1) argv2[2 * i + 1] = " ";
            }
            const argv_concat = try std.mem.concat(gpa, u8, argv2);
            try stdout.print("{s}\n", .{argv_concat});
            gpa.free(argv_concat);
            gpa.free(argv2);
        }
        try stdout.flush();

        if (download) {
            _ = std.process.run(gpa, io, .{
                .argv = argv,
            }) catch {
                log.warn("Couldn't download with curl. Use the command above to your needs", .{});
            };
        }
    } else {
        log.warn("No path provided", .{});
    }
}

const std = @import("std");
const ArrayList = std.ArrayList;
const AutoHashMap = std.AutoHashMap;
const HashMap = std.HashMap;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const log = std.log.scoped(.download_from_git);
