# frozen_string_literal: true

# These methods return the same collection they received, with new contents.
module Changes
  def self.labels(items) = items.map!(&:to_s)
  def self.counts(items:) = items.transform_values!(&:size)
  def self.bad_return(items) = items.replace([false])
  def self.nested(groups)
    groups.first.map!(&:to_s)
    groups
  end

  def self.nested_counts(groups)
    groups.fetch(:row).fetch(:counts).transform_values!(&:size)
    groups
  end

  def self.check_labels(items) = items
  def self.echo(items) = items
  def self.tagged(items) = items.tag
end

class Batch < Array
end
