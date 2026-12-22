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
                log.debug { '[tick] action=submit status=skipped reason=duplicate' }
                release&.call unless submitted_id == job[:operation_id]
                next submission
              end

              submitted_id = job[:operation_id]
              submission = Legion::Extensions::Tick::Helpers::Heartbeat.submit_work(operation: operation, release: release, **job)
            end
            if result[:error]
              log.warn '[tick] action=heartbeat status=failed reason=host_error'
              return { success: false, status: result[:error] }
            end
            if result[:status] == :skipped && result[:reason] == :stale_dream
              log.debug { '[tick] action=heartbeat status=skipped reason=stale_dream' }
              return { success: false, status: :stale_dream }
            end
            if result[:success] == false
              log.warn '[tick] action=heartbeat status=failed reason=host_refused'
              return { success: false, status: result[:status] || :failed }
            end
            if !submission && result[:status] == :skipped && result[:reason] == :in_flight
              log.debug { '[tick] action=heartbeat status=skipped reason=in_flight' }
              return { success: true, status: :skipped, reason: :in_flight }
            end

            submission || { success: true, status: :ticked }
          end
        end
      end
    end
  end
end
