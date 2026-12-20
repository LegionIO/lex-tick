# frozen_string_literal: true

require 'legion/logging'
require 'legion/extensions/tick/helpers/constants'
require 'legion/extensions/tick/helpers/state'
require 'legion/extensions/tick/helpers/timing'

module Legion
  module Extensions
    module Tick
      module Runners
        module Orchestrator
          include Legion::Logging::Helper
          # Standalone clients have no host runner injection.
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)

          def self.remote_invocable?
            false
          end

          def execute_tick(signals: [], phase_handlers: {}, enabled_optional_phases: [], **context)
            Legion::Extensions::Tick::Helpers::Constants.validate_optional_phases(phases: enabled_optional_phases)
            timing = Legion::Extensions::Tick::Helpers::Timing.current
            state = tick_state
            prepare_tick(state: state, signals: signals, timing: timing)
            phases = Legion::Extensions::Tick::Helpers::Constants.phases_for_mode(
              mode: state.mode, enabled_optional_phases: enabled_optional_phases
            )
            budgets = timing[:tick_budgets]
            budget = budgets.fetch(state.mode, budgets[:full_active])
            with_tick_span(state: state, phase_count: phases.size, budget: budget) do |_span|
              execute_tick_impl(state: state, phases: phases, budget: budget, signals: signals, timing: timing,
                                phase_handlers: phase_handlers, context: context)
            end
          end

          def evaluate_mode_transition(signals: [], emergency: nil, dream_complete: false, **)
            state = tick_state
            if Legion::Extensions::Tick::Helpers::Constants::EMERGENCY_TRIGGERS.include?(emergency)
              previous_mode = state.mode
              log.warn "[tick] emergency promotion triggered: #{emergency}"
              state.transition_to(new_mode: :full_active)
              return { transitioned: true, new_mode: :full_active, previous_mode: previous_mode, reason: :emergency }
            end

            timing = Legion::Extensions::Tick::Helpers::Timing.current
            activity = signal_activity(signals: signals, timing: timing)
            apply_transition(state: state, activity: activity, timing: timing, dream_complete: dream_complete)
          end

          # A host may have many independent tick clients. Peek without consuming
          # an override, advancing the clock or starting another timer.
          def idle_transition(**)
            state = tick_state
            return { due: true, mode: state.mode } if @mode_forced || state.mode == :dormant_active
            return { due: false, mode: state.mode } unless state.last_signal_at

            timing = Legion::Extensions::Tick::Helpers::Timing.current
            activity = signal_activity(signals: [], timing: timing)
            target = Legion::Extensions::Tick::Helpers::Timing.next_mode(
              state: state, activity: activity, timing: timing, dream_complete: false
            )
            { due: target != state.mode, mode: target }
          end

          def tick_status(**)
            status = tick_state.to_h
            log.debug "[tick] status query: mode=#{status[:mode]} tick_count=#{status[:tick_count]}"
            status
          end

          def set_mode(mode:, **)
            unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(mode)
              return { success: false, error: :invalid_mode, valid_modes: Legion::Extensions::Tick::Helpers::Constants::MODES }
            end

            previous = tick_state.mode
            tick_state.transition_to(new_mode: mode)
            @mode_forced = true
            log.info "[tick] mode forced: #{previous} -> #{mode} for one tick"
            { mode: mode }
          end

          private

          def prepare_tick(state:, signals:, timing:)
            activity = signal_activity(signals: signals, timing: timing)
            state.increment_tick
            state.record_activity(high_salience: activity[:high]) if activity[:present]

            log.debug "[tick] ##{state.tick_count} starting | mode=#{state.mode} signals=#{signals.size} max_salience=#{activity[:salience].round(2)}"

            # A forced mode overrides exactly one automatic evaluation.
            if @mode_forced
              log.debug "[tick] ##{state.tick_count} skipping mode evaluation (mode forced to #{state.mode})"
              @mode_forced = false
            else
              apply_transition(state: state, activity: activity, timing: timing)
            end
          end

          def signal_activity(signals:, timing:)
            maximum = signals.map { |signal| signal.is_a?(Hash) ? (signal[:salience] || 0.0) : 0.0 }.max || 0.0
            direct = signals.any? { |signal| signal.is_a?(Hash) && signal[:source_type] == :human_direct }
            high = direct || (!signals.empty? && maximum >= timing[:high_salience_threshold])
            { present: !signals.empty?, high: high, salience: maximum }
          end

          def apply_transition(state:, activity:, timing:, dream_complete: false)
            previous = state.mode
            target = Legion::Extensions::Tick::Helpers::Timing.next_mode(
              state: state, activity: activity, timing: timing, dream_complete: dream_complete
            )
            return { transitioned: false, current_mode: previous } if target == previous

            state.record_dream_completed if previous == :dormant_active && target == :dormant
            state.transition_to(new_mode: target, timing: timing)
            log.info "[tick] mode transition: #{previous} -> #{target} (threshold)"
            { transitioned: true, new_mode: target, previous_mode: previous, reason: :threshold }
          end

          def with_tick_span(state:, phase_count:, budget:, &)
            # The optional LegionIO host supplies OpenInference. Standalone clients can run without it.
            if defined?(Legion::Telemetry::OpenInference)
              Legion::Telemetry::OpenInference.agent_span(
                name: "tick-#{state.tick_count}", mode: state.mode,
                phase_count: phase_count, budget_ms: (budget * 1000).round, &
              )
            else
              yield(nil)
            end
          end

          def execute_tick_impl(state:, phases:, budget:, signals:, phase_handlers:, context:, timing:)
            start_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            ctx = {
              budget:         budget,
              start_time:     start_time,
              phase_handlers: phase_handlers,
              signals:        signals,
              context:        context
            }
            results = run_phases(phases, state, ctx)
            finish_dream_cycle(state: state, phases: phases, results: results, timing: timing)

            total_elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start_time
            skipped = phases - results.keys
            log_tick_complete(state, results, phases, total_elapsed, skipped)

            {
              tick_number:      state.tick_count,
              mode:             state.mode,
              phases_scheduled: phases,
              phases_executed:  results.keys,
              phases_skipped:   skipped,
              results:          results,
              elapsed:          total_elapsed
            }.merge(context.slice(:identity, :conversation_id, :exchange_id))
          rescue StandardError => e
            handle_exception(e, level: :error, handled: false, operation: 'tick.orchestrator.execute_tick',
                                tick: state.tick_count, mode: state.mode)
            raise
          ensure
            # Finished dreams have already switched to dormant. If a handler
            # interrupted the cycle, back off before propagating the exception.
            if state.mode == :dormant_active && phases == Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES
              state.record_dream_deferred
              state.transition_to(new_mode: :dormant, timing: timing)
            end
          end

          def run_phases(phases, state, ctx)
            results = {}
            budget = ctx[:budget]
            start_time = ctx[:start_time]
            log.debug "[tick] ##{state.tick_count} running #{phases.size} phases with #{budget}s budget"
            phases.each do |phase|
              elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start_time
              if elapsed >= budget
                log.debug "[tick] ##{state.tick_count} budget exhausted at #{elapsed.round(3)}s, skipping remaining phases"
                break
              end

              result = run_single_phase(phase, ctx[:phase_handlers][phase], state, ctx[:signals], results, **ctx[:context])
              state.record_phase(phase: phase, result: result)
              results[phase] = result
            end
            results
          end

          def run_single_phase(phase, handler, state, signals, results, **context)
            phase_start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            unavailable = phase_unavailable(phase: phase, handler: handler, results: results)
            result = unavailable || handler.call(state: state, signals: signals, prior_results: results, **context)
            phase_elapsed = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - phase_start) * 1000).round(3)
            status = result.is_a?(Hash) ? (result[:status] || :ok) : :ok
            log.debug "[tick] ##{state.tick_count} phase=#{phase} status=#{status} (#{phase_elapsed}ms)"
            unavailable ? result.merge(meaningful: false, elapsed_ms: phase_elapsed) : result
          end

          def phase_unavailable(phase:, handler:, results:)
            contract = Legion::Extensions::Tick::Helpers::Constants::OPTIONAL_PHASES[phase]
            return { status: :no_handler } unless handler || contract
            return unless contract
            return { status: :unavailable, reason: :missing_handler } unless handler

            missing = contract[:requires].reject { |dependency| phase_complete?(results[dependency]) }
            return if missing.empty?

            { status: :deferred, reason: :missing_prerequisites, phases: missing }
          end

          def phase_complete?(result)
            result.is_a?(Hash) && result.any? &&
              !result.values_at(:success, :meaningful).include?(false) &&
              result.values_at(:error, :skipped, :skip, :deferred).none? &&
              !Legion::Extensions::Tick::Helpers::Constants::INCOMPLETE_PHASE_STATUSES.include?(result[:status])
          end

          def log_tick_complete(state, results, phases, total_elapsed, skipped)
            skipped_suffix = skipped.empty? ? '' : " skipped=#{skipped}"
            log.debug "[tick] ##{state.tick_count} complete | mode=#{state.mode} " \
                      "phases=#{results.size}/#{phases.size} " \
                      "elapsed=#{(total_elapsed * 1000).round(1)}ms#{skipped_suffix}"
          end

          def finish_dream_cycle(state:, phases:, results:, timing:)
            return unless state.mode == :dormant_active
            return unless phases == Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES

            skipped = phases - results.keys
            failed = results.reject { |_, result| phase_complete?(result) }.keys
            state.transition_to(new_mode: :dormant, timing: timing)
            if skipped.empty? && failed.empty?
              state.record_dream_completed
              log.info '[tick] dream cycle complete; backing off to dormant'
            else
              state.record_dream_deferred
              log.info "[tick] dream cycle deferred; backing off to dormant skipped=#{skipped} failed=#{failed}"
            end
          end

          def tick_state
            @tick_state ||= Legion::Extensions::Tick::Helpers::State.new
          end
        end
      end
    end
  end
end
