# frozen_string_literal: true

require 'legion/extensions/tick/helpers/heartbeat'

module Legion
  module Extensions
    module Tick
      module Runners
        module Tick
          include Legion::Extensions::Helpers::Lex
          extend Legion::Extensions::Definitions
          extend Legion::Extensions::Tick::Helpers::Heartbeat

          definition :heartbeat,
                     desc:             'Run the heartbeat and submit a due review or goal operation.',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           {},
                     outputs:          { success: { type: :boolean }, status: { type: :symbol } }

          def heartbeat(**)
            operation = Legion::Extensions::Tick::Helpers::Heartbeat.operation
            unless operation
              Legion::Extensions::Tick::Runners::Orchestrator.execute_tick(signals: [], phase_handlers: {})
              return { success: true, status: :standalone }
            end

            submission = nil
            submitted_id = nil
            result = operation.call do |**job, &release|
              if submission
                release&.call unless submitted_id == job[:operation_id]
                next submission
              end

              submitted_id = job[:operation_id]
              submission = submit_work(operation: operation, release: release, **job)
            end
            return { success: false, status: result[:error] } if result[:error]
            return { success: false, status: :stale_dream } if result[:status] == :skipped && result[:reason] == :stale_dream

            submission || { success: true, status: :ticked }
          end

          private

          # Keep the job on the agent's node. Dispatch owns the worker pool and
          # Ingress owns task execution, completion, and relationship handling.
          def submit_work(operation:, release:, operation_id: nil, kind: :goal, principal: nil, **job)
            return { success: false, status: :invalid } unless operation_id.is_a?(String) && operation_id.ascii_only? && operation_id.match?(/\A[0-9a-f]{64}\z/)
            # Only the bound operator may supply an already resolved worker.
            # Ordinary native jobs retain the host's configured local policy.
            return { success: false, status: :invalid } unless principal.nil? || (defined?(Legion::Rbac::Principal) && principal.is_a?(Legion::Rbac::Principal))

            target, function, args = work_destination(kind, operation_id, job)
            return { success: false, status: :unavailable } unless target

            accepted = Legion::Dispatch.submit do
              next unless operation.equal?(Legion::Extensions::Tick::Helpers::Heartbeat.operation)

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
        end
      end
    end
  end
end
