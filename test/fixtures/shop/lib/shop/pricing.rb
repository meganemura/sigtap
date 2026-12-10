# frozen_string_literal: true

module Shop
  module Pricing
    def self.discount(code)
      code == "HALF" ? 50 : 0
    end

    def self.label(amount)
      amount.zero? ? nil : "#{amount} off"
    end
  end
end
