# frozen_string_literal: true

require_relative "lib/seen"

# The program's own random numbers go on from where the program left them.
srand(1)
Seen.pick((1..500).to_a)
puts "rand #{rand(1000)}"

# A wrong element far into a long list is still found.
late = (1..500).to_a
late[495] = "five"
Seen.pick(late)

# The enumerator has read nothing when the caller gets it.
lines = Seen.lines(StringIO.new("a\nb\nc\n"))
puts "lines #{lines.to_a.size}"
Seen.words("a b")

# An object with no `nil?`, no `class`, and no `==` of Object's goes through as any other.
Seen.ghost
puts "ghost returned"
Seen.keep(BasicObject.new, BasicObject.new, tag: BasicObject.new)
puts "kept"
