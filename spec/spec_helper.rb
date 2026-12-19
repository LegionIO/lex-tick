# frozen_string_literal: true

require 'bundler/setup'
require 'legion/logging'
require 'legion/settings'

Legion::Settings.load
Legion::Logging.setup(log_file: '/dev/null', level: 'fatal')

require 'legion/events'
require 'legion/runner'
require 'legion/extensions/core'
require 'legion/extensions/tick'

Legion::Extensions::Tick.build_settings

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end

RSpec.shared_context 'a hosted Tick timer' do
  let(:timers) { [] }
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
    allow(Concurrent::TimerTask).to receive(:new) do |execution_interval:, run_now:, &callback|
      timer = instance_double(Concurrent::TimerTask, execute: true, shutdown: true)
      timers << { timer: timer, interval: execution_interval, run_now: run_now, callback: callback }
      timer
    end
  end
end
