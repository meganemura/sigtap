# frozen_string_literal: true

# Like minitest/autorun, a file loaded with -r can register the work to
# run at exit before Ruby gets to the program itself.
require_relative "lib/shop/pricing"

at_exit { Shop::Pricing.label(0) }
