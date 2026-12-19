# frozen_string_literal: true

require 'legion/dispatch'
require 'legion/ingress'
require 'legion/extensions/definitions'
require 'legion/extensions/helpers/lex'
require 'legion/extensions/tick/helpers/local_runner'
require 'legion/extensions/tick/helpers/timer'

module Legion
  module Extensions
    module Tick
      module Runners
        module Tick
          include Legion::Extensions::Helpers::Lex
          extend Legion::Extensions::Definitions
          extend Legion::Extensions::Tick::Helpers::LocalRunner

          definition :heartbeat,
                     desc:             'Run the heartbeat and submit due goal work to Executive.',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           {},
                     outputs:          { success: { type: :boolean }, status: { type: :symbol } }

          def heartbeat(**)
            unless Legion::Extensions::Tick::Helpers::Timer.agent?
              Legion::Extensions::Tick::Runners::Orchestrator.execute_tick(signals: [], phase_handlers: {})
              return { success: true, status: :standalone }
            end

            submission = nil
            result = Legion::Gaia.heartbeat do |**job|
              submission = submit_goal(**job)
            end
            return { success: false, status: result[:error] } if result[:error]

            submission || { success: true, status: :ticked }
          end

          private

          # Keep the job on the agent's node. Dispatch owns the worker pool and
          # Ingress owns task execution, completion, and relationship handling.
          def submit_goal(tick:, started_at:, prepare_only:)
            # Executive is optional and only the host registers its runners.
            return { success: false, status: :unavailable } unless defined?(Legion::Extensions::Agentic::Executive::Runners::Goals)

            accepted = Legion::Dispatch.submit do
              Legion::Ingress.run(
                runner_class:  Legion::Extensions::Agentic::Executive::Runners::Goals,
                function:      'advance',
                source:        'lex-tick',
                payload:       { args: { tick: tick, started_at: started_at, prepare_only: prepare_only } },
                generate_task: true,
                check_subtask: true
              )
            end
            return { success: false, status: :rejected } unless accepted

            { success: true, status: :queued }
          end
        end
      end
    end
  end
end
