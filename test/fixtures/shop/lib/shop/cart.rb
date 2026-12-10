# frozen_string_literal: true

module Shop
  class Cart
    def initialize
      @lines = []
    end

    def add(name, price)
      @lines << [name, price]
      self
    end

    def total
      @lines.sum { _2 }
    end

    def empty?
      @lines.empty?
    end

    def names
      @lines.map(&:first)
    end
  end
end
