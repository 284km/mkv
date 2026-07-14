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
language findings this dogfood surfaced. The deepest one drove a language fix:
sustained load used to crash the server at ~8k commands with `region OOM`
(Mere's regions were fixed-cap bump blocks that aborted on overflow); as of
Mere v0.1.25 regions grow by chaining blocks, and an 80k-command concurrent
load runs clean. The honest remaining edge: growth is not reclamation —
per-command allocations still live for the process lifetime, so memory grows
with total traffic served. True per-request reclamation needs type-level
lifetime tracking, recorded in PAIN.md as the open memory-model question.

## Roadmap

- [x] M0 — `tcp_listen` / `tcp_accept` (the missing capability; Mere v0.1.24)
- [x] M1 — RESP parser/encoder; single connection, persistent, sequential
- [x] M2 — multi-client concurrency via the actor + channel model
- [ ] M3 — bounded/streaming values; graceful shutdown; per-request lifetime
