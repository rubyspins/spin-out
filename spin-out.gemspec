# frozen_string_literal: true

require_relative "lib/spin_out/version"

Gem::Specification.new do |spec|
  spec.name = "spin-out"
  spec.version = SpinOut::VERSION
  spec.authors = ["SpinOut contributors"]
  spec.summary = "Error reports for Road apps, on CRuby and Spinel"
  spec.description = "Sends unexpected errors to a server that speaks Sentry's protocol, from outside the request " \
                     "and without private data. No dependencies. Compiles natively with Spinel. Not Spinoff, the database gem."
  spec.license = "MIT"
  spec.homepage = "https://github.com/rubyspins/spin-out"
  spec.metadata = { "rubygems_mfa_required" => "true",
                    "changelog_uri" => "https://github.com/rubyspins/spin-out/blob/main/CHANGELOG.md",
                    "source_code_uri" => "https://github.com/rubyspins/spin-out" }
  spec.required_ruby_version = ">= 3.2"

  # Explicit file list works before the first git commit and ships both require spellings.
  spec.files = [
    "CHANGELOG.md",
    "LICENSE",
    "README.md",
    "spin.toml",
    "spin-out.rb",
    "spin_out.rb",
    *Dir.glob("lib/**/*.rb", base: __dir__).sort,
    *Dir.glob("sig/**/*.rbs", base: __dir__).sort
  ].uniq
  spec.require_paths = ["lib"]
  # rbs -I sig validate checks the signatures in sig/ (bin/verify runs it).
  spec.add_development_dependency "rbs", ">= 3.4", "< 5"
end
