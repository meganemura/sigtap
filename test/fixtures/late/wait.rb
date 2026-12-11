# frozen_string_literal: true

require_relative "lib/late"

# Waits to be ended by a signal, as a server does.
Late.step(1)
$stdout.puts "ready"
$stdout.flush
sleep 30
puts "never"
