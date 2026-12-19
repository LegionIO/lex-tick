# frozen_string_literal: true

require 'legion/extensions/actors/every'
require 'legion/extensions/tick'
require 'legion/extensions/tick/helpers/timer'

module Legion
  module Extensions
    module Tick
      module Actor
        class Tick < Legion::Extensions::Actors::Every
          include Legion::Extensions::Tick::Helpers::Timer

          run_now true
          check_subtask false
          remote_invocable false

          def initialize(**)
            return unless timer_allowed?

            interval = if Legion::Extensions::Tick::Helpers::Timer.agent?
                         Legion::Gaia.settings[:heartbeat_interval]
                       else
                         settings[:heartbeat_interval]
                       end
            @interval = positive_interval(key: :heartbeat_interval, value: interval)
            @active = true
            super
          end

          def function(**)
            :heartbeat
          end

          def time(**)
            @interval
          end

          # Every owns the initial delay and cancellation. Never sleep in boot.
          def delay(**)
            return 0 unless Legion::Extensions::Tick::Helpers::Jitter.jitter_enabled?

            Legion::Extensions::Tick::Helpers::Jitter.deterministic_jitter(task_name: self.class.name, interval_seconds: time)
          end
        end
      end
    end
  end
end
