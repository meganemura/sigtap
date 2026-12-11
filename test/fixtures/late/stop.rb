# frozen_string_literal: true

require_relative "lib/late"

# Another thread stops the calls, as a timeout does. The exception arrives
# in a call, in its check, or in the code that watches it, and leaves
# through `steps`, which then returns nothing.
main = Thread.current
Thread.new do
  sleep 0.3
  main.raise(Late::Stop)
end

begin
  Late.steps(Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5)
  puts "ran on"
rescue Late::Stop
  puts "stopped"
end
