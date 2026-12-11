# frozen_string_literal: true

require "stringio"

# Values that a check could change by looking at them: a long list that a
# checker picks from at random, an enumerator that reads as it runs, and an
# object with none of Object's methods.
module Seen
  autoload :Late, File.expand_path("late", __dir__)

  def self.pick(list) = list.first

  def self.lines(io) = io.each_line

  def self.words(text) = text.split

  def self.ghost = BasicObject.new

  def self.keep(thing, note = nil, tag: nil) = thing

  def self.name_of(thing) = thing.to_s

  def self.tally(counts) = counts.size
end
