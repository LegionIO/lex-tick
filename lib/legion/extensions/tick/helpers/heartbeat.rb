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

            # A scoped review requires the same live dispatcher as the timer.
            def ready_for_dream?(operation:, **)
              return false unless registered?(operation: operation)
              return false unless defined?(Legion::Dispatch) && Legion::Dispatch.respond_to?(:submit)
              return false unless defined?(Legion::Ingress) && Legion::Ingress.respond_to?(:run)

              !!defined?(Legion::Extensions::Agentic::Language::Runners::Dream)
            end

            # Keep the job on the agent's node. Dispatch owns the worker pool and
            # Ingress owns task execution, completion, and relationship handling.
            def submit_work(operation:, release:, operation_id: nil, kind: :goal, principal: nil, **job)
              return { success: false, status: :unavailable } unless registered?(operation: operation)
              unless operation_id.is_a?(String) && operation_id.ascii_only? && operation_id.match?(/\A[0-9a-f]{64}\z/)
                return { success: false, status: :invalid }
              end
              # Only the bound operator may supply an already resolved worker.
              # Ordinary native jobs retain the host's configured local policy.
              unless principal.nil? || (defined?(Legion::Rbac::Principal) && principal.is_a?(Legion::Rbac::Principal))
                return { success: false, status: :invalid }
              end

              target, function, args = work_destination(kind, operation_id, job)
              return { success: false, status: :unavailable } unless target

              accepted = Legion::Dispatch.submit do
                next unless registered?(operation: operation)

                Legion::Ingress.run(
                  runner_class:  target,
                  function:      function,
                  source:        'lex-tick',
                  payload:       { args: args },
                  generate_task: true,
                  check_subtask: kind == :goal,
                  **(principal ? { principal: principal } : {})
                )
              ensure
                release&.call
              end
              return { success: false, status: :rejected } unless accepted

              { success: true, status: :queued }
            ensure
              release&.call unless accepted
            end

            private

            def registered?(operation:)
              operation.respond_to?(:call) && operation.equal?(self.operation)
            end

            # The host may omit either extension. Only these two local
            # destinations and their explicit inputs are eligible.
            def work_destination(kind, operation_id, job)
              case kind
              when :goal
                return unless defined?(Legion::Extensions::Agentic::Executive::Runners::Goals)

                args = job.slice(:tick, :started_at, :prepare_only).merge(operation_id: operation_id)
                [Legion::Extensions::Agentic::Executive::Runners::Goals, 'advance', args]
              when :dream
                return unless defined?(Legion::Extensions::Agentic::Language::Runners::Dream)

                [Legion::Extensions::Agentic::Language::Runners::Dream, 'review', { operation_id: operation_id }]
              end
            end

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
