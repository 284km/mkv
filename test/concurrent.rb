# test/concurrent.rb -- the claim this program exists to make.
#
# mkv's README: "Under an 8-client / 3200-command stress test the shared-map
# version lost ~2% of writes; the actor version loses none." That is the whole
# argument for the actor, and it is a number, so it can be checked.
#
# Every client gets its OWN connection -- one shared connection would serialise
# the requests and the test would pass without the server ever having two in
# flight, which is the exact thing being tested.
#
#   ruby test/concurrent.rb <port> [clients] [per-client]
require "redis"

port     = Integer(ARGV[0] || 6380)
clients  = Integer(ARGV[1] || 8)
per      = Integer(ARGV[2] || 400)

threads = (0...clients).map do |c|
  Thread.new do
    r = Redis.new(host: "127.0.0.1", port: port, timeout: 10)
    per.times { |i| r.set("c#{c}:#{i}", "#{c}-#{i}") }
    r.close
  end
end
threads.each(&:join)

# Read every key back on a fresh connection. A write that was lost is a key
# that is missing or holds another client's value -- both are counted, because
# "present" and "correct" are different failures and a race can produce either.
r = Redis.new(host: "127.0.0.1", port: port, timeout: 10)
missing = 0
wrong   = 0
(0...clients).each do |c|
  (0...per).each do |i|
    v = r.get("c#{c}:#{i}")
    if v.nil? then missing += 1
    elsif v != "#{c}-#{i}" then wrong += 1
    end
  end
end
r.close

total = clients * per
puts "concurrent: #{clients} clients x #{per} writes = #{total}"
puts "concurrent: missing=#{missing} wrong=#{wrong}"
exit(missing.zero? && wrong.zero? ? 0 : 1)
