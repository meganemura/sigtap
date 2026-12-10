# frozen_string_literal: true

# Two processes that each break a signature of their own.
require_relative "lib/shop"

Shop::Pricing.label(0)
Process.wait(fork { Shop::Pricing.discount(nil) })
