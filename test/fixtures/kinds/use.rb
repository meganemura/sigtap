# frozen_string_literal: true

# Each method once in a way its signature takes, and once in a way it does not.
require_relative "lib/kinds"

Kinds.show(1)
Kinds.show(BasicObject.new)         # breaks: no `to_s`
Kinds.sum([1, 2])
Kinds.sum(5)                        # breaks: no `each`
Kinds.repeat(2, "ab")
Kinds.repeat("2", "ab")             # breaks: no `to_int`
Kinds.lookup(:a)
Kinds.lookup(:float)                # breaks: returns a Float
Kinds.call_name(Kinds::Shelf)
Kinds.call_name(1)                  # breaks: no `name`
Kinds.flip({ x: 1, y: 2 })
Kinds.flip({ x: 1 })                # breaks: no `y`
Kinds.weight(:small)
Kinds.weight(:huge)                 # breaks: not a size
Kinds.apply(->(n) { n.to_s }, 1)
Kinds.apply(method(:String), 3)     # breaks: a Method is no Proc
Kinds.rack
Kinds.rack(true)                    # breaks: returns a Box

box = Kinds::Box.new(1)
box.swap(2)
box.times(1, 2)
box.times(1, "2")                   # breaks: a String count

crate = Kinds::Crate.new(:tea)
crate.count
Kinds::Crate.new(:tea, "2").count   # breaks: a String count, and returns it
begin
  Kinds::Crate.new                  # breaks: no item, and raises
rescue ArgumentError
  nil
end

shelf = Kinds::Shelf.build(1)
Kinds::Shelf.build(BasicObject.new) # breaks: no Object
shelf.me
shelf.me(1)                         # breaks: not a Shelf
shelf.kind
shelf.kind(true)                    # breaks: a String
puts "used"
