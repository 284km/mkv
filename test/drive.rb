# test/drive.rb -- drive a RESP2 server through everything mkv claims, and
# print a transcript.
#
# The transcript is the point. Run this against mkv and against a real redis
# and diff the two: any line that differs is a place where mkv answers a real
# client differently from the server it is imitating. Nothing here is compared
# against a recording of mkv's own past output, which could only catch a change
# and never a mistake.
#
# The client is the `redis` gem -- a third-party implementation of the
# protocol. It is doing the parsing and the encoding, so "mkv speaks RESP2" is
# being asserted by something that was not written here.
#
#   ruby test/drive.rb <port>
require "redis"

port = Integer(ARGV[0] || 6380)
r = Redis.new(host: "127.0.0.1", port: port, timeout: 5)

def show(label, v)
  puts "#{label} => #{v.inspect}"
end

# Everything the README lists as supported, and the edges around each.
show "PING",            r.ping
show "ECHO",            r.echo("hello world")
show "ECHO-empty",      r.echo("")
show "ECHO-utf8",       r.echo("日本語")

show "GET-missing",     r.get("k1")
show "EXISTS-missing",  r.exists?("k1")
show "DEL-missing",     r.del("k1")

show "SET",             r.set("k1", "v1")
show "GET",             r.get("k1")
show "EXISTS",          r.exists?("k1")

show "SET-overwrite",   r.set("k1", "v2")
show "GET-overwrite",   r.get("k1")

show "SET-empty",       r.set("k2", "")
show "GET-empty",       r.get("k2")

show "SET-spaces",      r.set("k3", "a b c")
show "GET-spaces",      r.get("k3")

show "SET-utf8",        r.set("k4", "こんにちは")
show "GET-utf8",        r.get("k4")

show "SET-long",        r.set("k5", "x" * 4096)
show "GET-long-len",    r.get("k5").bytesize

show "DEL",             r.del("k1")
show "GET-after-DEL",   r.get("k1")
show "EXISTS-after-DEL", r.exists?("k1")
show "DEL-twice",       r.del("k1")

# Many keys, so the store is doing more than holding one entry.
50.times { |i| r.set("bulk:#{i}", "value-#{i}") }
show "BULK-count",      (0...50).count { |i| r.get("bulk:#{i}") == "value-#{i}" }
show "BULK-missing",    r.get("bulk:50")

r.close
