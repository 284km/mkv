#!/bin/sh
# verify.sh -- mkv driven by a real Redis client, and held to the claim it
# exists to make.
#
# WHAT THE ORACLE IS. The `redis` gem: a third-party implementation of RESP2
# that was not written here. It does the encoding and the parsing, so "mkv
# speaks the Redis wire protocol" is asserted by something with no stake in the
# answer. Nothing here is compared against a recording of mkv's own past
# output, which could catch a change and never a mistake.
#
# AND WHERE A REAL redis-server EXISTS, THE SAME TRANSCRIPT IS TAKEN FROM IT
# AND DIFFED. That is the strongest form: not "a client can talk to mkv" but
# "mkv answers a client the way the server it imitates does". Skipped loudly
# when redis-server is absent, because a differential with one side missing is
# not a weaker test, it is a different one.
#
# THE CONCURRENCY CHECK IS THE POINT OF THE PROGRAM. The README says the
# shared-map version lost ~2% of writes under 8 clients and the actor version
# loses none. That is a number, so it is checked -- with a connection per
# client, because one shared connection would serialise the requests and pass
# without the server ever holding two at once.
#
#   MERE=/path/to/mere sh verify.sh
#
# Needs ruby with the `redis` gem, and a C compiler. Skips loudly without the
# gem; fails without a compiler, which is not an environment question.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
MERE="${MERE:-mere}"
CC="${CC:-clang}"
PORT="${MKV_PORT:-6380}"
command -v "$MERE" >/dev/null 2>&1 || { echo "verify: no mere -- set MERE=/path/to/mere.exe" >&2; exit 1; }
command -v "$CC"   >/dev/null 2>&1 || { echo "verify: no C compiler -- set CC" >&2; exit 1; }
command -v ruby    >/dev/null 2>&1 || { echo "verify: SKIP -- no ruby, and the client is a ruby gem"; exit 0; }
ruby -e 'require "redis"' 2>/dev/null || { echo "verify: SKIP -- no `redis` gem (gem install redis)"; exit 0; }

TMP="$(mktemp -d)"
srv_pid=""
cleanup() {
  [ -n "$srv_pid" ] && kill "$srv_pid" 2>/dev/null
  [ -n "${redis_pid:-}" ] && kill "$redis_pid" 2>/dev/null
  rm -rf "$TMP"
}
trap cleanup EXIT

# A port already in use would make every check below fail for a reason that has
# nothing to do with this program, so it is asked about first and named.
if ruby -e 'require "socket"; TCPSocket.new("127.0.0.1", Integer(ARGV[0])).close' "$PORT" 2>/dev/null; then
  echo "verify: port $PORT is already in use -- set MKV_PORT" >&2
  exit 1
fi

"$MERE" -c "$ROOT/mkv.mere" > "$TMP/mkv.c" 2>"$TMP/emit.err" \
  || { echo "verify: mere -c failed"; sed -n '1,3p' "$TMP/emit.err"; exit 1; }
"$CC" -O2 -w "$TMP/mkv.c" -o "$TMP/mkv" 2>"$TMP/cc.err" \
  || { echo "verify: the emitted C did not compile"; sed -n '1,3p' "$TMP/cc.err"; exit 1; }

"$TMP/mkv" > "$TMP/mkv.log" 2>&1 &
srv_pid=$!
# The shell announces a job it kills; the kill is this script's own cleanup and
# not news, so the job is disowned where the shell supports it.
disown "$srv_pid" 2>/dev/null || true

# Wait for it to ACCEPT, not for a number of seconds. A sleep long enough to be
# safe is a sleep that is usually wasted, and one that is short enough to be
# quick fails on a loaded machine for no reason.
i=0
until ruby -e 'require "socket"; TCPSocket.new("127.0.0.1", Integer(ARGV[0])).close' "$PORT" 2>/dev/null; do
  i=$((i + 1))
  [ "$i" -gt 100 ] && { echo "verify: mkv never started listening on $PORT"; sed -n '1,5p' "$TMP/mkv.log"; exit 1; }
  sleep 0.1
done

fail=0

ruby "$ROOT/test/drive.rb" "$PORT" > "$TMP/mkv.transcript" 2>"$TMP/drive.err" || {
  echo "verify: the driver did not finish against mkv"; sed -n '1,5p' "$TMP/drive.err"; fail=1; }
lines=$(wc -l < "$TMP/mkv.transcript" | tr -d ' ')
[ "$lines" -gt 0 ] || { echo "verify: the driver produced no transcript"; fail=1; }
# Said exactly: completing the session proves mkv speaks enough RESP2 for a
# real client to keep talking. It does not check a single ANSWER -- that is
# what the differential below does, and where redis-server is absent this line
# must not be read as though it had.
if command -v redis-server >/dev/null 2>&1; then
  echo "  ok    protocol      a real client completed $lines exchanges"
else
  echo "  ok    protocol      a real client completed $lines exchanges (answers UNCHECKED -- no redis-server)"
fi

if ruby "$ROOT/test/concurrent.rb" "$PORT" 8 400 > "$TMP/conc.out" 2>&1; then
  echo "  ok    concurrency   $(sed -n '2p' "$TMP/conc.out")"
else
  echo "  FAIL  concurrency"; sed -n '1,3p' "$TMP/conc.out"; fail=1
fi

# The differential, where the other side exists.
if command -v redis-server >/dev/null 2>&1; then
  rport=$((PORT + 1))
  redis-server --port "$rport" --save '' --appendonly no --daemonize no > "$TMP/redis.log" 2>&1 &
  redis_pid=$!
  disown "$redis_pid" 2>/dev/null || true
  i=0
  until ruby -e 'require "socket"; TCPSocket.new("127.0.0.1", Integer(ARGV[0])).close' "$rport" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -gt 100 ] && break; sleep 0.1
  done
  if ruby "$ROOT/test/drive.rb" "$rport" > "$TMP/redis.transcript" 2>/dev/null; then
    if diff -u "$TMP/redis.transcript" "$TMP/mkv.transcript" > "$TMP/diff.out"; then
      echo "  ok    differential  identical to redis-server on every answer"
    else
      echo "  FAIL  differential  mkv and redis-server disagree"
      sed -n '1,20p' "$TMP/diff.out"; fail=1
    fi
  else
    echo "  skip  differential  redis-server did not answer the driver"
  fi
else
  echo "  skip  differential  no redis-server; the client is the oracle, the server is not"
fi

[ "$fail" -eq 0 ] || { echo "verify: failed"; exit 1; }
echo "verify: ok (client: redis gem $(ruby -e 'require "redis"; print Redis::VERSION' 2>/dev/null))"
