# frozen_string_literal: true

# Calls that a watcher can get wrong. Each line of output must be the same
# with and without sigtap, and only the calls marked "breaks" break a signature.
module Edges
  module_function

  def who_called = caller_locations(1, 1).first.label

  def leave = throw(:left, "thrown")

  def fail_with(message) = raise(ArgumentError, message)

  def each_twice(list, &block) = list.each(&block).each(&block)

  def greet(name, greeting = nil, loud: false) = "#{greeting || "hello"} #{name}#{"!" if loud}"

  def total(*numbers, **options) = numbers.sum + options.size

  def number(text)
    Integer(text)
  rescue ArgumentError
    nil
  end

  def patient(tries = [])
    tries << 1
    raise "again" if tries.size < 2

    tries.size
  rescue RuntimeError
    retry
  end

  def first_of(first, *) = first

  # A class with no body that ends: it is watched when the body around it ends.
  Tag = Data.define(:name) do
    def shout(mark = "!") = "#{name.upcase}#{mark}"
  end
end

class Edges::Box
  attr_reader :content
  attr_writer :note

  def initialize(content)
    @content = content
  end

  def open = content
  alias_method :unpack, :open

  %i[small large].each { |size| define_method(size) { |count = 1| "#{count} #{size}" } }
end

def main = Edges.who_called
puts main
puts catch(:left) { Edges.leave }
begin
  Edges.fail_with("refused")
rescue ArgumentError => e
  puts e.message
end
Edges.each_twice([1]) { puts _1 }
puts Edges.greet("ann")
puts Edges.greet("bob", loud: nil) # breaks: nil where the default is false
puts Edges.greet(:cy, "hi")        # breaks: Symbol
puts Edges.total(1, 2, a: 1)
puts Edges.number("7"), Edges.number("seven").inspect # breaks: the nil is the method's own, after its rescue
puts Edges.patient
puts Edges.first_of(1, 2)
tag = Edges::Tag.new(name: "tea")
puts tag.shout, tag.shout(1)       # breaks: Integer
box = Edges::Box.new("tea")
puts box.open, box.unpack, box.content
puts box.small, box.large(:two)    # breaks: Symbol
