const std = @import("std");

pub const Config = struct {
    listen_host: []const u8,
    listen_port: u16,
    forward_url: []const u8,
    forward_host: []const u8,
    forward_port: u16,
    forward_path: []const u8,
    forward_is_tls: bool,
    correlate_header: []const u8,
    export_path: ?[]const u8,
    verbose: bool,

    pub fn forwardHostPort(self: *const Config) []const u8 {
        _ = self;
        return ""; // resolved at proxy level
    }
};

pub const ParseError = error{
    MissingForwardUrl,
    InvalidListenAddress,
    InvalidForwardUrl,
    InvalidPort,
    UnknownFlag,
    HelpRequested,
};

const help_text =
    \\
    \\  ╔══════════════════════════════════════════════════════════════╗
    \\  ║                     ⚡ ZapTrace v0.1.0                     ║
    \\  ║         Visual Debugging for Webhook Chains                 ║
    \\  ╚══════════════════════════════════════════════════════════════╝
    \\
    \\  USAGE:
    \\    zaptrace --listen <:port> --forward <url> [OPTIONS]
    \\
    \\  REQUIRED:
    \\    --listen <:port|host:port>    Local address to listen on
    \\                                   Examples: :9000, 127.0.0.1:9000
    \\    --forward <url>               Target URL to forward webhooks to
    \\                                   Example: https://hooks.zapier.com/...
    \\
    \\  OPTIONS:
    \\    --correlate <header>          Header name for request correlation
    \\                                   Default: x-request-id
    \\    --export <path>               Export traces as JSON to this file
    \\    --verbose                     Show full request/response bodies
    \\    --help                        Show this help message
    \\
    \\  EXAMPLES:
    \\    zaptrace --listen :9000 --forward https://hooks.zapier.com/abc
    \\    zaptrace --listen :8080 --forward https://n8n.example.com/webhook/test \
    \\             --correlate x-request-id --export traces.json
    \\
;

pub fn parseArgs(allocator: std.mem.Allocator) ParseError!Config {
    var args = std.process.argsWithAllocator(allocator) catch return ParseError.InvalidListenAddress;
    defer args.deinit();
    _ = args.skip(); // skip program name

    var listen_addr: ?[]const u8 = null;
    var forward_url: ?[]const u8 = null;
    var correlate_header: []const u8 = "x-request-id";
    var export_path: ?[]const u8 = null;
    var verbose: bool = false;

    while (true) {
        const arg = args.next() orelse break;

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printHelp();
            return ParseError.HelpRequested;
        } else if (std.mem.eql(u8, arg, "--listen")) {
            listen_addr = args.next() orelse {
                printErr("--listen requires an argument (e.g. :9000)\n");
                return ParseError.InvalidListenAddress;
            };
        } else if (std.mem.eql(u8, arg, "--forward")) {
            forward_url = args.next() orelse {
                printErr("--forward requires a URL argument\n");
                return ParseError.MissingForwardUrl;
            };
        } else if (std.mem.eql(u8, arg, "--correlate")) {
            correlate_header = args.next() orelse {
                printErr("--correlate requires a header name\n");
                return ParseError.UnknownFlag;
            };
        } else if (std.mem.eql(u8, arg, "--export")) {
            export_path = args.next() orelse {
                printErr("--export requires a file path\n");
                return ParseError.UnknownFlag;
            };
        } else if (std.mem.eql(u8, arg, "--verbose") or std.mem.eql(u8, arg, "-v")) {
            verbose = true;
        } else {
            printErr("Unknown flag: ");
            printErr(arg);
            printErr("\n");
            return ParseError.UnknownFlag;
        }
    }

    const fwd = forward_url orelse {
        printHelp();
        return ParseError.MissingForwardUrl;
    };

    const listen = listen_addr orelse ":9000";

    // Parse listen address
    var l_host: []const u8 = "127.0.0.1";
    var l_port: u16 = 9000;

    if (listen[0] == ':') {
        l_port = std.fmt.parseInt(u16, listen[1..], 10) catch {
            printErr("Invalid listen port\n");
            return ParseError.InvalidPort;
        };
    } else {
        // host:port format
        if (std.mem.lastIndexOfScalar(u8, listen, ':')) |colon_idx| {
            l_host = listen[0..colon_idx];
            l_port = std.fmt.parseInt(u16, listen[colon_idx + 1 ..], 10) catch {
                printErr("Invalid listen port\n");
                return ParseError.InvalidPort;
            };
        } else {
            printErr("Invalid listen address format. Use :port or host:port\n");
            return ParseError.InvalidListenAddress;
        }
    }

    // Parse forward URL
    const parsed = parseUrl(allocator, fwd) catch {
        printErr("Invalid forward URL\n");
        return ParseError.InvalidForwardUrl;
    };

    return Config{
        .listen_host = l_host,
        .listen_port = l_port,
        .forward_url = fwd,
        .forward_host = parsed.host,
        .forward_port = parsed.port,
        .forward_path = parsed.path,
        .forward_is_tls = parsed.is_tls,
        .correlate_header = correlate_header,
        .export_path = export_path,
        .verbose = verbose,
    };
}

const ParsedUrl = struct {
    host: []const u8,
    port: u16,
    path: []const u8,
    is_tls: bool,
};

fn parseUrl(allocator: std.mem.Allocator, url: []const u8) !ParsedUrl {
    _ = allocator;

    var is_tls = false;
    var rest: []const u8 = url;

    if (std.mem.startsWith(u8, url, "https://")) {
        is_tls = true;
        rest = url[8..];
    } else if (std.mem.startsWith(u8, url, "http://")) {
        rest = url[7..];
    } else {
        return error.InvalidUrl;
    }

    // Split host and path
    var host: []const u8 = rest;
    var path: []const u8 = "/";

    if (std.mem.indexOfScalar(u8, rest, '/')) |slash_idx| {
        host = rest[0..slash_idx];
        path = rest[slash_idx..];
    }

    // Check for port in host
    var port: u16 = if (is_tls) 443 else 80;
    var hostname = host;

    if (std.mem.lastIndexOfScalar(u8, host, ':')) |colon_idx| {
        hostname = host[0..colon_idx];
        port = std.fmt.parseInt(u16, host[colon_idx + 1 ..], 10) catch {
            return error.InvalidPort;
        };
    }

    return ParsedUrl{
        .host = hostname,
        .port = port,
        .path = path,
        .is_tls = is_tls,
    };
}

fn printHelp() void {
    std.debug.print("{s}", .{help_text});
}

fn printErr(msg: []const u8) void {
    std.debug.print("{s}", .{msg});
}
