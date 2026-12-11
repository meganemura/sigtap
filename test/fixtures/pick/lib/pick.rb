# frozen_string_literal: true

# Signatures that tell two values of one class apart: one of the orders and
# one of the counts is not in its signature.
module Pick
  def self.go(order) = "by #{order}"

  def self.take(count) = count
end

Pick.go(:rule)
Pick.go(:random)
Pick.go(:rule)
Pick.take(3)
Pick.take(1)
Pick.take(3)
