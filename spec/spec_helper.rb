# frozen_string_literal: true

require 'bundler/setup'
require 'legion/logging'
require 'legion/settings'

# Keep standalone and child-process fixtures independent of DNS discovery.
ENV['LEGION_DNS_BOOTSTRAP'] = 'false'
Legion::Settings.load
Legion::Logging.setup(log_file: '/dev/null', level: 'fatal')

require_relative 'support/tick_host'
require 'legion/extensions/tick'

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end

RSpec.shared_context 'a hosted Tick timer' do
  let(:timer_settings) { Legion::Extensions::Tick.default_settings }

  around do |example|
    previous = Legion::Settings[:extensions][:tick]
    Legion::Settings[:extensions][:tick] = timer_settings
    example.run
  ensure
    Legion::Settings[:extensions][:tick] = previous
  end

  before do
    hide_const('Legion::Extensions::Cortex')
    hide_const('Legion::Gaia')
    stub_const('Legion::Dispatch', Module.new)
    stub_const('Legion::Ingress', Module.new)
  end
end
