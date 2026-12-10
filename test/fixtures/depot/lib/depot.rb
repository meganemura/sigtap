# frozen_string_literal: true

# A signature that allows more than the calls use.
module Depot
  def self.find(id, note = nil, strict: false)
    return nil if strict && id.is_a?(String)

    "item #{id}#{" (#{note})" if note}"
  end

  def self.size(of) = of.size

  def self.parse(text)
    Integer(text)
  rescue ArgumentError
    nil
  end

  def self.fetch(id)
    raise KeyError, "no item #{id}" if id.negative?

    "item #{id}"
  end
end

count = Integer(ENV.fetch("VISITS", "3"))
count.times { Depot.find(_1) }
Depot.find(7, strict: true)
Depot.size("abc")
Depot.size([1])
Depot.parse("7")
Depot.parse("seven") # a nil the method returned, after a rescue of its own
Depot.fetch(1)
begin
  Depot.fetch(-1) # leaves by the raise and returns nothing
rescue KeyError
  nil
end
Process.wait(fork { Depot.find("seven") }) if ENV["FORK"]
