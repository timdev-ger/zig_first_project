# ⚡ ZapTrace

**Visual Debugging for Webhook Chains — Built in Zig**

A ultrafast, local webhook proxy that intercepts HTTP requests between your automation tools (Zapier, n8n, Make, etc.) and their endpoints, visualizing them as real-time ASCII flowcharts in your terminal.

## Why ZapTrace?

There are webhook testers (webhook.site) and API proxies (mitmproxy), but nothing that specifically targets **automation chains** — showing correlated requests as a connected pipeline across multiple hops, not just individual requests.

## Features

- 🔄 **Local Reverse Proxy** — Accepts webhooks and forwards them to your target endpoint
- 📊 **Real-time ASCII Flowcharts** — Watch your chain unfold live in the terminal
- 🎨 **Color-coded Status** — Green (2xx), Yellow (3xx), Red (4xx/5xx)
- 📝 **Payload Diffs** — See what changed between incoming and outgoing payloads
- 🔗 **Chain Correlation** — Groups requests by `x-request-id` or custom headers
- 📦 **JSON Export** — Export traces for later analysis
- ⚡ **Sub-millisecond Overhead** — No GC, no runtime, single static binary

## Build

```bash
zig build
```

The binary will be at `zig-out/bin/zaptrace`.

## Usage

```bash
# Basic usage — proxy webhooks from port 9000 to Zapier
zaptrace --listen :9000 --forward https://hooks.zapier.com/hooks/catch/123/abc

# With custom correlation header and JSON export
zaptrace --listen :8080 --forward https://n8n.example.com/webhook/test \
         --correlate x-request-id \
         --export traces.json

# Verbose mode — show full payload diffs
zaptrace --listen :9000 --forward https://hooks.zapier.com/... --verbose
```

## Terminal Output

```
  ╔══════════════════════════════════════════════════════╗
  ║              ⚡ ZapTrace v0.1.0                     ║
  ║        Visual Webhook Chain Debugger                ║
  ╚══════════════════════════════════════════════════════╝

  Listen:     http://127.0.0.1:9000
  Forward:    https://hooks.zapier.com/hooks/catch/123/abc
  Correlate:  x-request-id

  [✓] POST 200 → /webhook (abc-123) ⏱ 45ms
  [✓] POST 200 ← /webhook (abc-123) ⏱ 120ms

  ══════════════════════════════════════════════════════
   ⚡ Chain: abc-123
      Total latency: 165ms  |  Hops: 2
  ══════════════════════════════════════════════════════

  ┌─────────────────────────────────────────────────┐
  │ [✓] IN  POST /webhook
  │   HTTP 200  ⏱ 45ms
  └─────────────────────────────────────────────────┘
                      │
                      ▼
  ┌─────────────────────────────────────────────────┐
  │ [✓] OUT POST /webhook
  │   HTTP 200  ⏱ 120ms
  └─────────────────────────────────────────────────┘
```

## How It Works

1. **Listen** — ZapTrace binds to a local port and accepts incoming webhook requests
2. **Capture** — Each request's method, headers, body, and timing are recorded
3. **Forward** — The request is forwarded to the configured target URL
4. **Correlate** — Requests are grouped into chains using the correlation header
5. **Render** — The chain is visualized as an ASCII flowchart in real-time
6. **Export** — Optionally, all traces are exported as JSON

## CLI Options

| Flag | Description | Default |
|------|-------------|---------|
| `--listen <:port>` | Local address to listen on | `:9000` |
| `--forward <url>` | Target URL to forward to | *required* |
| `--correlate <header>` | Header for request correlation | `x-request-id` |
| `--export <path>` | Export traces as JSON file | *none* |
| `--verbose` | Show full payload diffs | `false` |
| `--help` | Show help message | — |

## JSON Export Format

```json
{
  "zaptrace_version": "0.1.0",
  "exported_at": 1711324800,
  "chain_count": 1,
  "chains": [
    {
      "correlation_id": "abc-123",
      "hop_count": 2,
      "total_latency_us": 165000,
      "has_errors": false,
      "hops": [
        {
          "id": 0,
          "method": "POST",
          "path": "/webhook",
          "status_code": 200,
          "latency_us": 45000,
          "direction": "incoming",
          "request_body": "{...}",
          "response_body": "{...}"
        }
      ]
    }
  ]
}
```

## Requirements

- [Zig](https://ziglang.org/) 0.13+ for building
- No runtime dependencies — ships as a single static binary

## License

MIT
