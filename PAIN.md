# PAIN — language findings surfaced by mkv

The point of a dogfood is to find where the language hurts. `mkv` was aimed at
one untested capability (accepting TCP connections) and one untested regime
(many clients at once). Here is what it found, in order of depth.

## P1 — no server-side TCP (fixed upstream, v0.1.24)

The runtime had a full TCP *client* FFI (`tcp_connect` / `tcp_read` /
`tcp_write` / `tcp_close`, on fd handles + a flat byte arena) used by the
Postgres/Redis clients, and a monolithic HTTP-specific `http_serve`, but **no
generic `tcp_listen` / `tcp_accept`**. A Redis-wire server needs raw framing
and persistent connections, so `http_serve` did not fit.

**Fix:** added `tcp_listen : int -> int` (socket + `SO_REUSEADDR` + bind +
listen) and `tcp_accept : int -> int` (blocking accept) as native FFI, emitted
against the same arena + POSIX sockets as `tcp_connect`. `SIGPIPE` is ignored so
a client disconnecting mid-write drops the connection, not the process. A Mere
program can now be a TCP server, not just a client.

## P2 — a shared mutable map races across threads (fixed in-app; type-system gap fixed upstream, Mere v0.1.29)

Serving connections on separate threads while sharing one mutable `Map`
**compiles** — the type system classifies the map as shareable — but the native
map is a lock-free array (`keys[]` / `values[]` / `len++`, realloc on growth)
with no synchronization. Under 8 concurrent clients doing 200 SET-then-GET each,
~2% of GETs returned nil for a key that SET had just acknowledged: classic lost
updates from concurrent `len++` / realloc.

Root cause of the *silent* part: the Send/Sync classifier treats a region-bound
container's region marker (a type variable) optimistically, so `Map` (and `Vec`)
are judged Send + Sync and cross a `spawn` boundary without complaint — even
though the design intends region-bound containers to be thread-local.

**Fix (in-app):** the actor model above — never share the map; route every
command through one owner thread. **Fix (upstream, Mere v0.1.29):**
region-bound mutable containers (`Map` / `Vec` / `StrBuf`) are now classified
`!Send && !Sync`, so capturing one in a spawned thread is a compile error —
and the compile path (`mere -c`) now runs the same spawn-capture / borrow /
channel-Send analyses as the interpreter, which it previously skipped
entirely. The actor model (channels are Send+Sync) compiles unchanged; this
very server is the regression test for that.

## P3 — allocator exhaustion in a long-lived process (partially fixed upstream, v0.1.25; reclamation open)

This is the deepest finding, and the real result of the exercise. Two
allocators bit:

- **The byte arena** (`mem_alloc`) is a 16 MB bump allocator with no free, and
  its bump pointer was neither thread-safe nor bounds-checked. Allocating
  per-connection buffers inside the handler threads both raced on the bump
  pointer and exhausted the arena after ~8 connections — silently, by writing
  past its end. *Worked around in-app* with a fixed pool of buffers allocated
  once in the main thread and recycled over a channel of free slots (200
  sequential connections: clean). *Fixed upstream* (v0.1.25): the bump pointer
  is now mutex-guarded and bounds-checked, so exhaustion fails loudly instead
  of corrupting memory.

- **The default region** (where Mere values live) was a 4 MB, never-freed bump
  block that **aborted** on overflow. Idiomatic per-command code — building the
  reply string, consing the argument list, the request tuple — all allocates
  there and is never reclaimed, so a sustained concurrent load (~8,000 commands)
  crashed the server with `region OOM`. A recycled buffer pool cannot help:
  these are language-level allocations, not arena buffers. *Fixed upstream*
  (v0.1.25): **regions now grow by chaining geometrically larger blocks**
  (blocks never move, so pointers stay valid). The same load, and a 10× larger
  one (80,000 commands, 8 concurrent clients), now runs clean.

**What remains open — growth is not reclamation.** The server's memory still
grows in proportion to total traffic served (~a few hundred bytes per command),
because per-command allocations live for the process lifetime. `region R { ... }`
blocks *do* free at scope exit, so a per-command region is the natural idea —
but a stored value (from `SET`) must outlive the command, and the map keeps the
pointer without copying, so it would dangle; and string/cons allocations always
target the default region regardless of the enclosing block. Making per-request
allocation reclaimable while stored values escape to the store's lifetime was
the crux.

**Resolved upstream (Mere v0.1.30–31), driven by this finding.** Two stages:
containers now *own their contents* (`map_set` deep-copies key and value into
the map's region; channel payloads copy through a per-message region so a
sender's scratch can die while the message is in flight), and `region R { }`
blocks now capture every value allocation in their body and reclaim it at
exit, copying the block's result out. This server adopted a per-command region
in both the connection handler and the store owner — see `mkv.mere` — and
under a sustained load of 5×80k commands with fresh connections each round,
**RSS now stays flat** (~10 MB oscillation, no growth with total traffic
served), where it previously grew without bound and, before v0.1.25, aborted
at ~8k commands.

Remaining micro-edges, recorded honestly: an overwrite-heavy `SET` workload
still grows the store's own region slowly (a replaced value's old copy leaks
in the bump region — tens of bytes per overwrite), and closure environments
are deliberately program-lifetime. Neither has been a practical limit in
testing.
