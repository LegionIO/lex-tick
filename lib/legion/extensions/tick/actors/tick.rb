# frozen_string_literal: true

require 'legion/extensions/tick'
require 'legion/extensions/tick/helpers/heartbeat'

module Legion
  module Extensions
    module Tick
      module Actor
        class Tick < Legion::Extensions::Actors::Every
          run_now true
          check_subtask false
          remote_invocable false

          def initialize(**)
            return unless self.class.enabled && settings[:enabled] != false
            return if Legion::Extensions.const_defined?(:Cortex, false)

            interval = if Legion::Extensions::Tick::Helpers::Heartbeat.agent?
                         Legion::Gaia.settings[:heartbeat_interval]
                       else
                         settings[:heartbeat_interval]
                       end
            seconds = Float(interval, exception: false)
            @interval = seconds&.finite? && seconds.positive? ? seconds : Legion::Extensions::Tick.default_settings[:heartbeat_interval]
            # Validate the initial offset before Every creates its timer.
            @delay = if Legion::Extensions::Tick::Helpers::Jitter.jitter_enabled?
                       Legion::Extensions::Tick::Helpers::Jitter.deterministic_jitter(task_name: self.class.name, interval_seconds: @interval)
                     else
                       0
                     end
            @active = true
            super
          end

          def active?(**) = @active == true
          alias enabled? active?

          # Every may already have enqueued the first callback when cancelled.
          def runner(**)
            super() if active?
          end

          def cancel(**)
            @active = false
            super()
          end

          def function(**)
            :heartbeat
          end

          def time(**)
            @interval
          end

          # Every owns the initial delay and cancellation. Never sleep in boot.
          def delay(**)
            @delay
          end
        end
      end
    end
  end
end
