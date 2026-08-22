# mkv

A tiny key-value server written in [Mere](https://merelang.org/) that speaks
the Redis wire protocol (RESP2), so it can be driven by an ordinary Redis
client.

```sh
mere -c mkv.mere > m.c && clang -O2 m.c -o mkv && ./mkv
# in another shell:
redis-cli -p 6380 set greeting hello
redis-cli -p 6380 get greeting        # => "hello"
```

Supported commands: `PING`, `ECHO`, `SET`, `GET`, `DEL`, `EXISTS` (and a
stub `COMMAND` so `redis-cli` connects cleanly).

## Why it exists

`mkv` is a dogfood: a real program built to push on a capability the language
did not have. Every earlier Mere network program was a *client* (a Postgres,
Redis, or HTTP client). A server is their mirror, and it needs one thing the
runtime lacked — the ability to **accept** inbound TCP connections, not just
open outbound ones. Building `mkv` added that capability
(`tcp_listen` / `tcp_accept`, Mere v0.1.24) and then stress-tested the part of
the language that had never been exercised under real load: **many clients at
once**.

## Concurrency: sharing by communicating

Serving several clients concurrently means several threads reaching for one
key-value store. The obvious approach — share the mutable map across the
connection threads — compiles, but it races: the map is a lock-free structure,
so concurrent writes are lost. `mkv` instead uses an **actor**: one owner
thread holds the map and is the only thread that ever touches it. Each
connection runs on its own thread and never sees the store — it sends the
parsed command down a shared request channel and waits for the reply on its
own reply channel. The store never crosses a thread boundary, so there is no
race and no lock. Under an 8-client / 3200-command stress test the shared-map
version lost ~2% of writes; the actor version loses none.

Connections are served through a fixed pool of pre-allocated buffers, handed
out over a channel of free slots that doubles as a concurrency limit, so memory
stays bounded and is reused across connections.

## Status & limits

`mkv` is a demonstration, not a production cache. See [PAIN.md](PAIN.md) for the
language findings this dogfood surfaced — the deepest one drove three language
releases. Sustained load used to crash the server at ~8k commands with
`region OOM`; v0.1.25 made regions grow instead of aborting, but memory still
grew with total traffic served. As of Mere v0.1.30–31 (copy-on-store +
reclaiming `region` blocks), each command runs in a per-command region in both
the connection handler and the store owner, and **RSS stays flat under
sustained load** (measured: 5×80k commands, fresh connections each round, no
growth). The remaining micro-edges are recorded in PAIN.md.

## Roadmap

- [x] M0 — `tcp_listen` / `tcp_accept` (the missing capability; Mere v0.1.24)
- [x] M1 — RESP parser/encoder; single connection, persistent, sequential
- [x] M2 — multi-client concurrency via the actor + channel model
- [x] M3 — per-request lifetime (per-command regions; Mere v0.1.30–31)
- [ ] M4 — bounded/streaming values; graceful shutdown

## v0.2: the store compacts (mere-gcheap)

The store owner is now a [mere-gcheap](https://github.com/284km/mere-gcheap)
`Gcloop` step. The library owns a region loop that carries the store across
arenas: between requests, when the writes since the last compaction outgrow
the live size, the live entries are copied into a fresh arena and the old one
-- holding every overwritten value and deleted entry -- is released.

Before this, the store's arena grew with total traffic served, not with live
data: `map_set` orphans the old copy inside the arena, and `map_delete`
returns nothing to the allocator. The per-request `region` blocks could never
reach those bytes -- they reclaim each request's own scratch, and the store's
dead entries are precisely what outlives a request.

Measured, 300k SETs overwriting 50 keys (~30 MB of dead copies), identical
client, same commands byte-for-byte before and after:

| | server RSS after churn |
|---|---|
| v0.1 (map only) | 36.0 MiB, linear in traffic |
| v0.2 (Gcloop)   | **1.8 MiB**, bounded by live size |
