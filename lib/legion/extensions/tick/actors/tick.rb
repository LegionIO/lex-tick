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
            unless self.class.enabled && settings[:enabled] == true
              log.debug { '[tick] action=timer status=skipped reason=disabled' }
              return
            end
            if Legion::Extensions.const_defined?(:Cortex, false)
              log.debug { '[tick] action=timer status=skipped reason=cortex' }
              return
            end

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
            log.info "[tick] action=timer status=started interval_s=#{@interval} delay_s=#{@delay}"
          end

          def active?(**) = @active == true && self.class.enabled && settings[:enabled] == true
          alias enabled? active?

          # GAIA drains before the host cancels extension timers.
          def runner(**)
            return if Legion::Settings[:client][:shutting_down] == true

            super() if active?
          end

          def cancel(**)
            was_active = @active
            @active = false
            super().tap { log.info '[tick] action=timer status=cancelled' if was_active }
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
