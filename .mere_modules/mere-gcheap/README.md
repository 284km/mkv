# mere-gcheap

Garbage collection for [Mere](https://github.com/merelang/mere) programs, as a
library. Mere itself has no collector -- its own values live in regions, and
the runtime never traces anything. What a long-running program still
accumulates is *its own* dead data: entries overwritten in a Map orphan their
old copies inside the map's arena, and `map_delete` removes the entry without
returning bytes. This package reclaims that, in ordinary Mere, on top of one
language feature: the region-carrying loop (`region R loop x { .. }`,
mere >= 0.1.296).

Two layers:

- **`gcloop.mere`** -- the compaction loop, for table-shaped state (a KV
  store, a session table). You provide a `step` function; the library owns a
  region loop that carries your store across arenas and, between steps, when
  the writes since the last compaction outgrow the live size, copies the live
  entries into a fresh arena and releases the old one. The copy is the
  compaction. Write through `Gcloop.put` / `Gcloop.del` -- the trigger counts
  writes, because entry counts cannot see overwrite churn (measured: an
  overwrite-only workload never triggered an entry-count collector and one
  arena quietly held every dead copy).

- **`heap.mere`** -- an id-keyed object store, for graph-shaped state. Ids
  come from a counter (never `map_len`: after a collection drops entries a
  length-derived id collides with a survivor). `Heap.collect` marks from your
  roots through your `children : 'v -> int list` and fills a caller-provided
  fresh heap with the live entries, ids preserved. Roots are yours to
  ENUMERATE, not to intuit -- this library's first embedding picked ten root
  tables out of a hundred and twenty by intuition, and the collector ate the
  current Thread object out from under a Mutex.

## Install

```
cd my_app
mkdir -p .mere_modules
git clone https://github.com/284km/mere-gcheap .mere_modules/mere-gcheap
```

## Use

```
import "mere-gcheap/gcloop.mere";

let served = Gcloop.run (fn st ->
  match next_request () with
  | Quit -> GDone (Gcloop.len st)
  | Set (k, v) -> let _ = Gcloop.put st k v in GMore
  | Del k -> let _ = Gcloop.del st k in GMore);
```

Two rules the types cannot enforce:

- do not let the store escape `step` (a global, a return value): after a
  compaction the old handle names a released arena. Take it from the
  argument, every call.
- a safepoint is between steps. One step that runs forever is never
  collected.

## What it will not collect

Mere values that are not in the carried store (regions already handle those);
functions, channels, thread handles (a region loop's carry refuses them, by
type); and anything reachable only from a root you forgot to list.

## Gate

```
MERE=/path/to/mere ./scripts/gate.sh
```

Every test runs on the interpreter and the C backend and must agree byte for
byte; the churn test's peak footprint is asserted (<= 8 MiB against ~10 MB of
churn), because the right printed answer can come from a build that never
compacted anything.
