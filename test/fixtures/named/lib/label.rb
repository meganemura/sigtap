# frozen_string_literal: true

# A module whose own `name` takes an argument, which RBS::Test cannot ask for its name.
module Label
  def self.name(field) = field.to_s
end

module Plain
  def self.twice(text) = text * 2
end

puts Label.name(:price)
puts Plain.twice(2)
