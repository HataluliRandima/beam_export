# Choosing staged vs chunked downloads

`BeamExport.Plug` offers two ways to send an export over HTTP. They differ in when
the database connection is released.

| | `send_staged_export/4` | `send_chunked_export/4` |
|---|---|---|
| Database connection held | While rows are read and written to disk | For the whole download |
| Slow or stalled client | Holds no connection | Holds a connection until it finishes or disconnects |
| Disk usage | One temporary file per in-flight export | None |
| Time to first byte | After the whole file is written | Immediate |
| Errors | Raised before the response starts (a normal 500) | Can happen mid-download, after a `200` was sent |
| `Content-Length` | Yes (`sendfile`) | No (chunked transfer encoding) |
| Telemetry `destination` | `:file` | `:chunked` |

## Use staged downloads by default

`send_staged_export/4` is the safe choice for anything reachable from the public
internet. A handful of slow clients cannot exhaust your pool, failures produce a
proper error response, and browsers can show download progress because the size
is known.

Its costs: the user waits for the whole export before the download starts, and
very large exports can exceed proxy timeouts. Move those to a background job; see
[Background exports with Oban](background-exports-oban.md).

## Use chunked downloads for fast, trusted clients

`send_chunked_export/4` starts sending immediately and needs no disk. It fits
internal tools, service-to-service calls and other clients you know read quickly.

Because the response has already started, a failure halfway through cannot become
a 500: the client receives a truncated body. Clients must treat a download that
ends without the full chunked terminator as failed. On the server side, the
telemetry `:exception` event reports the error, and a client that disconnects
early produces a `:stop` event with `halted: true`.

## Rule of thumb

* Public endpoint, unknown clients: **staged**.
* Export too big to finish within your proxy timeout: **background job** with
  `BeamExport.to_file/3`.
* Internal, fast clients, and you want bytes flowing immediately: **chunked**.
