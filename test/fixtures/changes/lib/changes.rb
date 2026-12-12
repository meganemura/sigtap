# frozen_string_literal: true

# These methods return the same collection they received, with new contents.
module Changes
  def self.labels(items) = items.map!(&:to_s)
  def self.counts(items:) = items.transform_values!(&:size)
  def self.bad_return(items) = items.replace([false])
  def self.echo(items) = items
  def self.tagged(items) = items.tag
end

class Batch < Array
end
