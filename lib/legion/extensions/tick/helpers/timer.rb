# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      module Helpers
        module Timer
          # GAIA is optional. A standalone Tick installation can have just its settings.
          def self.agent?(**)
            defined?(Legion::Gaia) && Legion::Gaia.respond_to?(:heartbeat) &&
              Legion::Gaia.started? && !Legion::Gaia.router_mode?
          end

          def enabled?(**)
            @active == true
          end

          # Every starts in its constructor. Guard a callback already queued at cancellation.
          def runner(**)
            return unless enabled?

            super()
          end

          def cancel(**)
            @active = false
            super()
          end

          private

          def timer_allowed?
            # The optional Cortex extension owns scheduling when installed.
            self.class.enabled && !Legion::Extensions.const_defined?(:Cortex, false) && settings[:enabled] != false
          end

          def positive_interval(key:, value:)
            seconds = Float(value, exception: false)
            return seconds if seconds&.finite? && seconds.positive?

            Legion::Extensions::Tick.default_settings.fetch(key)
          end
        end
      end
    end
  end
end
