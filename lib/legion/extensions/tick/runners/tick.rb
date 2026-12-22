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
                     outputs:          { success: { type: :boolean }, status: { type: :symbol }, reason: { type: :symbol } }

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
              submission = Legion::Extensions::Tick::Helpers::Heartbeat.submit_work(operation: operation, release: release, **job)
            end
            return { success: false, status: result[:error] } if result[:error]
            return { success: false, status: :stale_dream } if result[:status] == :skipped && result[:reason] == :stale_dream
            return { success: false, status: result[:status] || :failed } if result[:success] == false
            return { success: submission.fetch(:success), status: submission.fetch(:status) } if submission
            return { success: true, status: :skipped, reason: :in_flight } if result[:status] == :skipped && result[:reason] == :in_flight
            return { success: true, status: :ticked } unless result[:status] == :deferred
            return { success: true, status: :deferred, reason: :foreground } if result[:reason] == :foreground

            { success: true, status: :deferred }
          end
        end
      end
    end
  end
end
