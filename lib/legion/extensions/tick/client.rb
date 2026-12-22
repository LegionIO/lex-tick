# frozen_string_literal: true

require 'legion/logging'
require 'legion/extensions/tick/helpers/constants'
require 'legion/extensions/tick/helpers/state'
require 'legion/extensions/tick/runners/orchestrator'

module Legion
  module Extensions
    module Tick
      class Client
        include Legion::Logging::Helper
        include Legion::Extensions::Tick::Runners::Orchestrator

        def initialize(mode: :dormant, **)
          @tick_state = Legion::Extensions::Tick::Helpers::State.new(mode: mode)
        end

        private

        attr_reader :tick_state
      end
    end
  end
end
