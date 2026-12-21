# frozen_string_literal: true

require 'legion/extensions/tick'

module Legion
  module Extensions
    module Tick
      module Actor
        class Tick < Legion::Extensions::Actors::Every
          run_now true
          check_subtask false
          remote_invocable false

          def initialize(**)
            return unless self.class.enabled && settings[:enabled] == true
            return if Legion::Extensions.const_defined?(:Cortex, false)

            @interval = Float(settings[:heartbeat_interval], exception: false)
            raise ArgumentError, 'tick.heartbeat_interval must be positive finite seconds' unless @interval&.finite? && @interval.positive?

            # Validate the initial offset before Every creates its timer.
            @delay = case settings[:jitter_enabled]
                     when true
                       Legion::Extensions::Tick::Helpers::Jitter.deterministic_jitter(task_name: self.class.name, interval_seconds: @interval)
                     when false
                       0
                     else
                       raise ArgumentError, 'tick.jitter_enabled must be a boolean'
                     end
            @active = true
            super
          end

          def active?(**) = @active == true && self.class.enabled && settings[:enabled] == true
          alias enabled? active?

          # Every may already have enqueued a callback before disable or cancel.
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
