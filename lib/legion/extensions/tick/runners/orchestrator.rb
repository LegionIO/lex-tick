# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      module Runners
        module Orchestrator
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)

          def self.remote_invocable?
            false
          end

          def execute_tick(signals: [], phase_handlers: {}, enabled_optional_phases: [], **context)
            Legion::Extensions::Tick::Helpers::Constants.validate_optional_phases(phases: enabled_optional_phases)
            state = tick_state
            prepare_tick(state: state, signals: signals)
            phases = Legion::Extensions::Tick::Helpers::Constants.phases_for_mode(
              mode: state.mode, enabled_optional_phases: enabled_optional_phases
            )
            budget = Legion::Extensions::Tick::Helpers::Constants.tick_budget(mode: state.mode)
            with_tick_span(state: state, phase_count: phases.size, budget: budget) do |_span|
              execute_tick_impl(state: state, phases: phases, budget: budget, signals: signals,
                                phase_handlers: phase_handlers, context: context)
            end
          end

          def evaluate_mode_transition(signals: [], emergency: nil, dream_complete: false, **) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
            state = tick_state
            previous_mode = state.mode

            # Emergency promotion
            if emergency && Legion::Extensions::Tick::Helpers::Constants::EMERGENCY_TRIGGERS.include?(emergency)
              log.warn "[tick] emergency promotion triggered: #{emergency}"
              state.transition_to(new_mode: :full_active)
              return { transitioned: true, new_mode: :full_active, previous_mode: previous_mode, reason: :emergency }
            end

            # Check signal-based promotions
            max_salience = signals.map { |s| s.is_a?(Hash) ? (s[:salience] || 0.0) : 0.0 }.max || 0.0
            has_human = signals.any? { |s| s.is_a?(Hash) && s[:source_type] == :human_direct }

            new_mode = case state.mode
                       when :dormant
                         if has_human || max_salience >= Legion::Extensions::Tick::Helpers::Constants::HIGH_SALIENCE_THRESHOLD
                           :full_active
                         elsif signals.any?
                           :sentinel
                         elsif state.seconds_since_signal >= Legion::Extensions::Tick::Helpers::Constants::DREAM_IDLE_THRESHOLD && dream_backoff_elapsed?(state)
                           :dormant_active
                         else
                           :dormant
                         end
                       when :dormant_active
                         if max_salience >= Legion::Extensions::Tick::Helpers::Constants::HIGH_SALIENCE_THRESHOLD || has_human
                           :full_active
                         elsif dream_complete
                           state.record_dream_completed
                           :dormant
                         else
                           :dormant_active
                         end
                       when :sentinel
                         if has_human || max_salience >= Legion::Extensions::Tick::Helpers::Constants::HIGH_SALIENCE_THRESHOLD
                           :full_active
                         elsif state.seconds_since_signal >= Legion::Extensions::Tick::Helpers::Constants::SENTINEL_TIMEOUT
                           :dormant
                         elsif state.seconds_since_signal >= Legion::Extensions::Tick::Helpers::Constants::SENTINEL_TO_DREAM_THRESHOLD &&
                               dream_backoff_elapsed?(state)
                           :dormant_active
                         else
                           :sentinel
                         end
                       when :full_active
                         if full_active_cooldown_elapsed(state) >= Legion::Extensions::Tick::Helpers::Constants::ACTIVE_TIMEOUT
                           :sentinel
                         else
                           :full_active
                         end
                       end

            if new_mode == state.mode
              { transitioned: false, current_mode: state.mode }
            else
              state.transition_to(new_mode: new_mode)
              log.info "[tick] mode transition: #{previous_mode} -> #{new_mode} (threshold)"
              { transitioned: true, new_mode: new_mode, previous_mode: previous_mode, reason: :threshold }
            end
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

          def prepare_tick(state:, signals:)
            state.increment_tick

            max_salience = signals.map { |s| s.is_a?(Hash) ? (s[:salience] || 0.0) : 0.0 }.max || 0.0
            has_human = signals.any? { |s| s.is_a?(Hash) && s[:source_type] == :human_direct }
            state.record_signal(salience: max_salience, source_type: (has_human ? :human_direct : nil)) unless signals.empty?

            log.debug "[tick] ##{state.tick_count} starting | mode=#{state.mode} signals=#{signals.size} max_salience=#{max_salience.round(2)}"

            # Skip automatic mode evaluation for the one tick following a forced set_mode call.
            # @mode_forced is set by set_mode and cleared here so the force lasts exactly one cycle.
            if @mode_forced
              log.debug "[tick] ##{state.tick_count} skipping mode evaluation (mode forced to #{state.mode})"
              @mode_forced = false
            else
              evaluate_mode_transition(signals: signals)
            end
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

          def execute_tick_impl(state:, phases:, budget:, signals:, phase_handlers:, context:)
            start_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            ctx = {
              budget:         budget,
              start_time:     start_time,
              phase_handlers: phase_handlers,
              signals:        signals,
              context:        context
            }
            results = run_phases(phases, state, ctx)
            finish_dream_cycle(state, phases, results)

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
              state.transition_to(new_mode: :dormant)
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

          def finish_dream_cycle(state, phases, results)
            return unless state.mode == :dormant_active
            return unless phases == Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES

            skipped = phases - results.keys
            failed = results.reject { |_, result| phase_complete?(result) }.keys
            state.transition_to(new_mode: :dormant)
            if skipped.empty? && failed.empty?
              state.record_dream_completed
              log.info '[tick] dream cycle complete; backing off to dormant'
            else
              state.record_dream_deferred
              log.info "[tick] dream cycle deferred; backing off to dormant skipped=#{skipped} failed=#{failed}"
            end
          end

          def full_active_cooldown_elapsed(state)
            if state.last_high_salience_at
              state.seconds_since_high_salience
            elsif state.last_signal_at
              state.seconds_since_signal
            else
              Legion::Extensions::Tick::Helpers::Constants::ACTIVE_TIMEOUT
            end
          end

          def dream_backoff_elapsed?(state)
            state.seconds_since_dream_completed >= Legion::Extensions::Tick::Helpers::Constants::DREAM_BACKOFF_INTERVAL &&
              state.seconds_since_dream_deferred >= Legion::Extensions::Tick::Helpers::Constants::DREAM_BACKOFF_INTERVAL
          end

          def tick_state
            @tick_state ||= Legion::Extensions::Tick::Helpers::State.new
          end
        end
      end
    end
  end
end
