# frozen_string_literal: true

# A signature that allows more than the calls use.
module Depot
  def self.find(id, note = nil, strict: false)
    return nil if strict && id.is_a?(String)

    "item #{id}#{" (#{note})" if note}"
  end

  def self.size(of) = of.size
end

count = Integer(ENV.fetch("VISITS", "3"))
count.times { Depot.find(_1) }
Depot.find(7, strict: true)
Depot.size("abc")
Depot.size([1])
Process.wait(fork { Depot.find("seven") }) if ENV["FORK"]
