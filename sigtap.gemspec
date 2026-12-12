# frozen_string_literal: true

require_relative "lib/sigtap/version"

Gem::Specification.new do |spec|
  spec.name = "sigtap"
  spec.version = Sigtap::VERSION
  spec.summary = "Check real calls against RBS signatures while the code runs to its end: traces with sampling and one report"
  spec.authors = ["meganemura"]
  spec.homepage = "https://github.com/meganemura/sigtap"
  spec.license = "MIT"
  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir["lib/**/*.rb", "sig/manifest.yaml", "sig/**/*.rbs", "exe/*", "README.md", "README.ja.md", "LICENSE", "CHANGELOG.md"]
  spec.bindir = "exe"
  spec.executables = ["sigtap"]
  # sigtap calls RBS::Test's type checker, which is not a public API, so it
  # follows one major version of rbs.
  spec.add_dependency "rbs", "~> 4.0"
end
