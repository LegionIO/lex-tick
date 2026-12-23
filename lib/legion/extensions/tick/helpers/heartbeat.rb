# frozen_string_literal: true

require 'concurrent/atomic/atomic_reference'
require 'legion/logging'
require 'legion/settings'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Heartbeat
          @registration = Concurrent::AtomicReference.new

          # Host binding only. No operation is exposed on the job receiver.
          class << self
            include Legion::Logging::Helper

            def operation(**)
              # An empty registration revokes legacy discovery permanently.
              current = registration.get
              return current[:operation] if current

              legacy = legacy_operation
              current = registration.get
              current ? current[:operation] : legacy
            end

            def operation=(callback)
              # A new registration invalidates queued work even if a host
              # reinstalls the same callable on a subsequent boot.
              registration.set({ operation: callback }.freeze)
            end

            def unbind!(operation:, **)
              current = registration.get
              return false unless operation && current && current[:operation].equal?(operation)

              # A concurrent replacement owns a different registration.
              registration.compare_and_set(current, {}.freeze)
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
              handoff = Concurrent::AtomicReference.new(release)
              current = registration.get
              unless registered?(operation: operation, current: current)
                log.debug { '[tick] action=submit status=unavailable reason=stale_binding' }
                return { success: false, status: :unavailable }
              end
              unless valid_operation_id?(operation_id)
                log.warn '[tick] action=submit status=invalid reason=operation_id'
                return { success: false, status: :invalid }
              end
              # Only the bound operator may supply an already resolved worker.
              # Ordinary native jobs retain the host's configured local policy.
              unless principal.nil? || (defined?(Legion::Rbac::Principal) && principal.is_a?(Legion::Rbac::Principal))
                log.warn '[tick] action=submit status=invalid reason=principal'
                return { success: false, status: :invalid }
              end

              target, function, payload = work_destination(kind, operation_id, job)
              unless target
                log.warn '[tick] action=submit status=unavailable reason=missing_destination'
                return { success: false, status: :unavailable }
              end

              submitted = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
              accepted = Legion::Dispatch.submit do
                reason = discard_reason(operation: operation, current: current, kind: kind, payload: payload)
                if reason
                  log.debug { "[tick] action=pickup kind=#{kind} status=discarded reason=#{reason}" }
                  next
                end

                delay = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - submitted
                log.debug { "[tick] action=pickup kind=#{kind} queue_ms=#{(delay * 1000).round(1)}" }
                result = Legion::Ingress.run(
                  runner_class:  target,
                  function:      function,
                  source:        'lex-tick',
                  payload:       payload,
                  generate_task: true,
                  check_subtask: kind == :goal,
                  **(principal ? { principal: principal } : {})
                )
                log.warn "[tick] action=ingress kind=#{kind} status=blocked" if result.is_a?(Hash) && result[:status] == 'task.blocked'
                result
              ensure
                handoff.get_and_set(nil)&.call
              end
              unless accepted
                log.warn "[tick] action=submit kind=#{kind} status=rejected reason=dispatch_refused"
                return { success: false, status: :rejected }
              end

              log.info "[tick] action=submit kind=#{kind} status=queued"
              { success: true, status: :queued }
            ensure
              # A worker may finish or raise before submit returns.
              handoff.get_and_set(nil)&.call unless accepted
            end

            private

            attr_reader :registration

            def valid_operation_id?(operation_id)
              operation_id.is_a?(String) && operation_id.ascii_only? && operation_id.match?(/\A[0-9a-f]{64}\z/)
            end

            def registered?(operation:, current: registration.get)
              operation.respond_to?(:call) && operation.equal?(current&.fetch(:operation, nil)) && current.equal?(registration.get)
            end

            def discard_reason(operation:, current:, kind:, payload:)
              return :stale_binding unless registered?(operation: operation, current: current)

              :tenant_changed if kind == :goal && payload[:tenant_id] != Legion::Settings.dig(:data, :tenant_id)
            end

            # The host may omit either extension. Only these two local
            # destinations and their explicit inputs are eligible.
            def work_destination(kind, operation_id, job)
              case kind
              when :goal
                return unless defined?(Legion::Extensions::Agentic::Executive::Runners::Goals)

                args = job.slice(:tick, :started_at, :prepare_only).merge(operation_id: operation_id)
                # Optional host metadata belongs to the tracked task. Never
                # take the scope from the submitted job or the caller.
                tenant = Legion::Settings.dig(:data, :tenant_id)
                raise ArgumentError, 'data.tenant_id must be nil or a nonempty tenant name' unless tenant.nil? || (tenant.is_a?(String) && !tenant.strip.empty?)

                payload = { args: args }
                payload[:tenant_id] = tenant.dup.freeze if tenant
                [Legion::Extensions::Agentic::Executive::Runners::Goals, 'advance', payload]
              when :dream
                return unless defined?(Legion::Extensions::Agentic::Language::Runners::Dream)

                [Legion::Extensions::Agentic::Language::Runners::Dream, 'review', { args: { operation_id: operation_id } }]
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
