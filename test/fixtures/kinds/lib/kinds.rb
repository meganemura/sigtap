# frozen_string_literal: true

# Methods whose signatures use each kind of type a signature can name.
module Kinds
  def self.show(_value) = "shown"

  def self.sum(list) = list.respond_to?(:each) ? list.sum : list

  def self.repeat(count, text) = text * Integer(count)

  def self.lookup(key) = key == :float ? 1.5 : 1

  def self.call_name(_thing) = "named"

  def self.flip(point) = [point[:x].to_s, point[:y].to_i]

  def self.weight(size) = size == :small ? 1 : nil

  def self.apply(block, value) = block.call(value)

  def self.rack(broken = false) = broken ? Box.new(1) : Rack.new

  class Box
    def initialize(item)
      @item = item
    end

    def swap(item)
      old = @item
      @item = item
      old
    end

    def times(item, count) = [item] * Integer(count)
  end

  class Crate
    # Written in Ruby, so the `new` the signatures make from `initialize` is watched.
    def self.new(*parts) = super

    def initialize(item, count = 1)
      @item = item
      @count = count
    end

    def count = @count
  end

  class Shelf
    def self.build(_from) = new

    def me(other = nil) = other || self

    def kind(name = false) = name ? self.class.name : self.class
  end

  Rack = Shelf
end
