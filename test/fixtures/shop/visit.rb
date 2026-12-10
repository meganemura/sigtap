# frozen_string_literal: true

# One visit to the shop, with the calls the signatures do not allow:
# a discount code of nil, a label of nil, and a price as a Float.
require_relative "lib/shop"

cart = Shop::Cart.new
count = Integer(ENV.fetch("VISITS", "3"))
count.times { cart.add("tea", 300) }
cart.add("cake", 4.5)
cart.total
cart.empty?
cart.names
count.times { Shop::Pricing.discount(nil) }
Shop::Pricing.discount("HALF")
Shop::Pricing.label(0)
puts "visited"
