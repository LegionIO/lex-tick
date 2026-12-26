# frozen_string_literal: true

require File.expand_path('lib/legion/extensions/tick/version', __dir__)

Gem::Specification.new do |spec|
  spec.name          = 'lex-tick'
  spec.version       = Legion::Extensions::Tick::VERSION
  spec.authors       = ['Esity']
  spec.email         = ['matthewdiverson@gmail.com']

  spec.summary       = 'LEX Tick'
  spec.description   = 'Atomic cognitive processing cycle (16 phases, 4 modes, 10 dream phases) for brain-modeled agentic AI'
  spec.homepage      = 'https://github.com/LegionIO/lex-tick'
  spec.license       = 'MIT'
  spec.required_ruby_version = '>= 3.4'

  spec.metadata['homepage_uri'] = spec.homepage
  spec.metadata['source_code_uri'] = "#{spec.homepage}/tree/main"
  spec.metadata['documentation_uri'] = "#{spec.homepage}/blob/main/README.md"
  spec.metadata['changelog_uri'] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata['bug_tracker_uri'] = 'https://github.com/LegionIO/lex-tick/issues'
  spec.metadata['rubygems_mfa_required'] = 'true'

  spec.files = Dir.chdir(__dir__) do
    Dir['{lib,spec}/**/*.rb'] + %w[lex-tick.gemspec Gemfile README.md CHANGELOG.md LICENSE]
  end
  spec.require_paths = ['lib']

  spec.add_dependency 'concurrent-ruby',  '>= 1.2'
  spec.add_dependency 'legion-cache',     '>= 1.3.11'
  spec.add_dependency 'legion-crypt',     '>= 1.4.9'
  spec.add_dependency 'legion-data',      '>= 1.4.17'
  spec.add_dependency 'legion-json',      '>= 1.2.1'
  spec.add_dependency 'legion-logging',   '>= 1.5.0'
  spec.add_dependency 'legion-settings',  '>= 1.4.5'
  spec.add_dependency 'legion-transport', '>= 1.3.9'
end
