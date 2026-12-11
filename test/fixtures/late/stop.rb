# frozen_string_literal: true

require_relative "lib/late"

# Another thread stops the calls, as a timeout does. With every call checked,
# most of the time goes to the check, so the exception arrives during one.
main = Thread.current
Thread.new do
  sleep 0.3
  main.raise(Late::Stop)
end

count = 0
deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
begin
  count = Late.step(count) while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
  puts "ran on"
rescue Late::Stop
  puts "stopped"
end
