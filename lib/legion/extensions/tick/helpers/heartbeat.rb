# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      module Helpers
        module Heartbeat
          @lock = Mutex.new

          # Host binding only. No operation is exposed on the job receiver.
          class << self
            def operation(**)
              # An explicit nil revokes a registration. Even after shutdown
              # this process must never rediscover a detached host.
              @lock.synchronize { return @operation if defined?(@operation) }
              legacy = legacy_operation
              @lock.synchronize { defined?(@operation) ? @operation : legacy }
            end

            def operation=(callback)
              @lock.synchronize { @operation = callback }
            end

            private

            # Published GAIA 0.10.0 accepts any Tick version and predates
            # registration. It can drain signals but cannot submit work.
            def legacy_operation
              return unless defined?(Legion::Gaia::VERSION) && Legion::Gaia.respond_to?(:heartbeat)
              return if Legion::Gaia.respond_to?(:bind_goal_operations, true)
              return unless Legion::Gaia.respond_to?(:started?) && Legion::Gaia.respond_to?(:router_mode?)

              heartbeat = Legion::Gaia.method(:heartbeat)
              return if heartbeat.parameters.any? { |kind, name| kind == :block || name == :schedule_dream }
              return unless Legion::Gaia.started? && !Legion::Gaia.router_mode?

              -> { heartbeat.call }
            end
          end

          # Inherit this hook so the builder does not list it as a job.
          def skip_routes(**) = [:heartbeat]
        end
      end
    end
  end
end
