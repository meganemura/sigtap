# frozen_string_literal: true

# Signatures that tell two values of one class apart: one of the orders and
# one of the counts is not in its signature. `only` does not take the order
# its signature rules out, where `go` does.
module Pick
  def self.go(order) = "by #{order}"

  def self.take(count) = count

  def self.only(order)
    raise ArgumentError, "no order #{order}" unless order == :rule

    "by rule"
  end
end

Pick.go(:rule)
Pick.go(:random)
Pick.go(:rule)
Pick.take(3)
Pick.take(1)
Pick.take(3)
Pick.only(:rule)
begin
  Pick.only(:random)
rescue ArgumentError
  nil
end
