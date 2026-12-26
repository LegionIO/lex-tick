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
          extend self
          include Legion::Logging::Helper
          include Legion::Extensions::Tick::Helpers::Timing

          # The host injects Lex during discovery. Standalone clients mix in
          # these operations without loading the host or its definition DSL.
          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

            definition :execute_tick,
                       desc:             'Run a bounded phase schedule and report its results.',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           {
                         signals: { type: :array }, phase_handlers: { type: :hash }, enabled_optional_phases: { type: :array }
                       },
                       outputs:          {
                         success: { type: :boolean }, tick_number: { type: :integer }, mode: { type: :symbol }, scheduled_mode: { type: :symbol },
                         elapsed: { type: :float }, budget: { type: :float },
                         phases_scheduled: { type: :array }, phases_executed: { type: :array }, phases_skipped: { type: :array },
                         results: { type: :hash }, identity: { type: :string }, conversation_id: { type: :string }, exchange_id: { type: :string }
                       }
            definition :evaluate_mode_transition,
                       desc:             'Apply the next transition, including emergency promotion or dream completion.',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           { signals: { type: :array }, emergency: { type: :symbol }, dream_complete: { type: :boolean } },
                       outputs:          {
                         success: { type: :boolean }, transitioned: { type: :boolean }, new_mode: { type: :symbol },
                         previous_mode: { type: :symbol }, current_mode: { type: :symbol }, reason: { type: :symbol }
                       }
            definition :idle_transition,
                       desc:             'Check the next idle mode without consuming a forced tick.',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           {},
                       outputs:          { success: { type: :boolean }, due: { type: :boolean }, mode: { type: :symbol } }
            definition :tick_status,
                       desc:             'Report the current mode, signal history and tick progress.',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           {},
                       outputs:          {
                         success: { type: :boolean }, mode: { type: :symbol }, tick_count: { type: :integer }, current_phase: { type: :symbol },
                         last_signal_at: { type: :time }, last_high_salience_at: { type: :time }, last_dream_completed_at: { type: :time },
                         last_dream_deferred_at: { type: :time }, phases_completed: { type: :array }
                       }
            definition :set_mode,
                       desc:             'Force a valid mode for one tick.',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           { mode: { type: :symbol, required: true } },
                       outputs:          { success: { type: :boolean }, mode: { type: :symbol }, error: { type: :symbol }, valid_modes: { type: :array } }
          end

          def execute_tick(signals: [], phase_handlers: {}, enabled_optional_phases: [], **context)
            Legion::Extensions::Tick::Helpers::Constants.validate_optional_phases(phases: enabled_optional_phases)
            state = tick_state
            timing = state.settings
            Legion::Extensions::Tick::Helpers::Timing.validate!(settings: timing)
            prepare_tick(state: state, signals: signals, timing: timing)
            phases = Legion::Extensions::Tick::Helpers::Constants.phases_for_mode(
              mode: state.mode, enabled_optional_phases: enabled_optional_phases
            )
            budget = timing[:tick_budgets][state.mode]
            history_limit = timing[:mode_history_limit]
            with_tick_span(state: state, phase_count: phases.size, budget: budget) do |_span|
              execute_tick_impl(state: state, phases: phases, budget: budget, signals: signals, history_limit: history_limit,
                                phase_handlers: phase_handlers, context: context)
            end
          end

          def evaluate_mode_transition(signals: [], emergency: nil, dream_complete: false, **)
            state = tick_state
            if Legion::Extensions::Tick::Helpers::Constants::EMERGENCY_TRIGGERS.include?(emergency)
              previous_mode = state.mode
              log.warn "[tick] emergency promotion triggered: #{emergency}"
              state.transition_to(new_mode: :full_active)
              return { success: true, transitioned: true, new_mode: :full_active, previous_mode: previous_mode, reason: :emergency }
            end

            timing = state.settings
            Legion::Extensions::Tick::Helpers::Timing.validate!(settings: timing)
            activity = signal_activity(signals: signals, timing: timing)
            apply_transition(state: state, activity: activity, timing: timing, dream_complete: dream_complete)
          end

          # A host may have many independent tick clients. Peek without consuming
          # an override, advancing the clock or starting another timer.
          def idle_transition(**)
            state = tick_state
            if @mode_forced || state.mode == :dormant_active
              log.debug { "[tick] action=idle_transition due=true target=#{state.mode} reason=#{@mode_forced ? :forced : :dream_active}" }
              return { success: true, due: true, mode: state.mode }
            end

            timing = state.settings
            Legion::Extensions::Tick::Helpers::Timing.validate!(settings: timing)
            activity = signal_activity(signals: [], timing: timing)
            target = Legion::Extensions::Tick::Helpers::Timing.next_mode(
              state: state, activity: activity, timing: timing, dream_complete: false
            )
            due = target != state.mode
            log.debug { "[tick] action=idle_transition due=true current=#{state.mode} target=#{target} reason=threshold" } if due
            { success: true, due: due, mode: target }
          end

          def tick_status(**)
            status = tick_state.to_h.merge(success: true)
            log.debug { "[tick] action=tick_status mode=#{status[:mode]} tick=#{status[:tick_count]} phases=#{status[:phases_completed].size}" }
            status
          end

          def set_mode(mode:, **)
            unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(mode)
              log.warn '[tick] action=set_mode status=rejected reason=invalid_mode'
              return { success: false, error: :invalid_mode, valid_modes: Legion::Extensions::Tick::Helpers::Constants::MODES }
            end

            previous = tick_state.mode
            tick_state.transition_to(new_mode: mode)
            @mode_forced = true
            log.info "[tick] mode forced: #{previous} -> #{mode} for one tick"
            { success: true, mode: mode }
          end

          private

          def prepare_tick(state:, signals:, timing:)
            activity = signal_activity(signals: signals, timing: timing)
            state.increment_tick
            state.record_activity(high_salience: activity[:high]) if activity[:present]

            # A forced mode overrides exactly one automatic evaluation.
            if @mode_forced
              log.debug { "[tick] action=transition status=skipped reason=forced mode=#{state.mode}" }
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
            return { success: true, transitioned: false, current_mode: previous } if target == previous

            state.record_dream_completed if previous == :dormant_active && target == :dormant
            state.transition_to(new_mode: target, history_limit: timing[:mode_history_limit])
            log.info "[tick] mode transition: #{previous} -> #{target} (threshold)"
            { success: true, transitioned: true, new_mode: target, previous_mode: previous, reason: :threshold }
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

          def execute_tick_impl(state:, phases:, budget:, signals:, phase_handlers:, context:, history_limit:)
            start_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            scheduled_mode = state.mode
            ctx = {
              budget:         budget,
              start_time:     start_time,
              phase_handlers: phase_handlers,
              signals:        signals,
              context:        context.except(:elapsed, :budget)
            }
            results = run_phases(phases, state, ctx)
            finish_dream_cycle(state: state, phases: phases, results: results, history_limit: history_limit, context: context, signals: signals)

            total_elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start_time
            skipped = phases - results.keys
            if total_elapsed >= budget
              log.warn "[tick] action=deadline tick=#{state.tick_count} mode=#{scheduled_mode} elapsed_ms=#{(total_elapsed * 1000).round(1)} " \
                       "budget_ms=#{(budget * 1000).round(1)} skipped=#{skipped.size} next_phase=#{skipped.first || :none}"
            end
            if signals.any? || scheduled_mode == :dormant_active
              log.info "[tick] action=schedule tick=#{state.tick_count} mode=#{scheduled_mode} visited=#{results.size} unvisited=#{skipped.size} " \
                       "elapsed_ms=#{(total_elapsed * 1000).round(1)}"
            end

            {
              success:          true,
              tick_number:      state.tick_count,
              scheduled_mode:   scheduled_mode,
              mode:             state.mode,
              phases_scheduled: phases,
              phases_executed:  results.keys,
              phases_skipped:   skipped,
              results:          results,
              budget:           budget.to_f,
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
              state.transition_to(new_mode: :dormant, history_limit: history_limit)
            end
          end

          def run_phases(phases, state, ctx)
            results = {}
            budget = ctx[:budget]
            start_time = ctx[:start_time]
            if ctx[:signals].any? || state.mode == :dormant_active
              log.debug do
                "[tick] action=schedule mode=#{state.mode} signals=#{ctx[:signals].size} phases=#{phases.size} budget_ms=#{(budget * 1000).round(1)}"
              end
            end
            phases.each do |phase|
              elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start_time
              break if elapsed >= budget

              context = ctx[:context]
              context = context.merge(elapsed: elapsed, budget: budget.to_f) if phase == :homeostasis_regulation
              result = run_single_phase(phase, ctx[:phase_handlers][phase], state, ctx[:signals], results, **context)
              state.record_phase(phase: phase, result: result)
              results[phase] = result
            end
            results
          end

          def run_single_phase(phase, handler, state, signals, results, **context)
            tick = state.tick_count
            unavailable = phase_unavailable(phase: phase, handler: handler, results: results)
            active = signals.any? || state.mode == :dormant_active
            log.debug { "[tick] action=phase tick=#{tick} phase=#{phase} status=starting" } if active && !unavailable
            phase_start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            result = unavailable || handler.call(**context, state: state, signals: signals, prior_results: results)
            phase_elapsed = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - phase_start) * 1000).round(3)
            status = phase_outcome(result)
            if phase_failed?(status: status)
              log.warn "[tick] action=phase tick=#{tick} phase=#{phase} status=#{status} elapsed_ms=#{phase_elapsed}"
            elsif active
              log.debug do
                reason = " reason=#{unavailable[:reason]}" if unavailable && unavailable[:reason]
                "[tick] action=phase tick=#{tick} phase=#{phase} status=#{status}#{reason} elapsed_ms=#{phase_elapsed}"
              end
            end
            unavailable ? result.merge(meaningful: false, elapsed_ms: phase_elapsed) : result
          end

          def phase_failed?(status:)
            %i[failed error failure timeout].include?(status)
          end

          def phase_outcome(result)
            if !result.is_a?(Hash) || result.empty?
              :no_result
            elsif Legion::Extensions::Tick::Helpers::Constants::INCOMPLETE_PHASE_STATUSES.include?(result[:status]) &&
                  (!result[:error] || phase_failed?(status: result[:status]))
              result[:status]
            elsif result[:success] == false || result[:error]
              :failed
            elsif result[:skip] || result[:skipped]
              :skipped
            elsif result[:deferred]
              :deferred
            else
              result[:meaningful] == false ? :no_result : :ok
            end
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
            phase_outcome(result) == :ok
          end

          def incomplete_dream_phases(phases:, results:)
            phases.group_by do |phase|
              status = results.key?(phase) ? phase_outcome(results[phase]) : :budget_skipped
              phase_failed?(status: status) ? :failed : status
            end.except(:ok)
          end

          def finish_dream_cycle(state:, phases:, results:, history_limit:, context:, signals:)
            return unless state.mode == :dormant_active
            return unless phases == Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES

            state.transition_to(new_mode: :dormant, history_limit: history_limit)
            if context[:dream]
              ready = pending_journal?(context: context, signals: signals, results: results)
              state.record_dream_deferred(awaiting_journal: ready)
              log.debug { "[tick] action=dream status=deferred reason=#{ready ? :pending_journal : :ineligible_review}" }
              return
            end

            incomplete = incomplete_dream_phases(phases: phases, results: results)
            if incomplete.empty?
              state.record_dream_completed
              log.info '[tick] dream cycle complete; backing off to dormant'
            else
              state.record_dream_deferred
              details = incomplete.map { |status, names| "#{status}=#{names}" }.join(' ')
              log.info "[tick] dream cycle deferred tick=#{state.tick_count} mode=dormant #{details}"
            end
          end

          # A trusted in-process callback may defer narration to the job engine.
          # The receipt remains provisional until the host verifies the journal.
          def pending_journal?(context:, signals:, results:)
            dream = context[:dream]
            narration = results[:dream_narration]
            signals.empty? && dream.is_a?(Hash) && !dream[:scope].to_s.strip.empty? &&
              !context[:identity].to_s.strip.empty? && dream[:identity] == context[:identity] &&
              narration.is_a?(Hash) && journal_candidate?(dream: dream, narration: narration)
          end

          def journal_candidate?(dream:, narration:)
            completed = phase_complete?(narration) && narration[:status] == :completed && narration[:success] == true
            deferred = dream[:defer].is_a?(Proc) && narration[:status] == :deferred && narration[:reason] == :pending_journal &&
                       narration[:success] != false && narration.values_at(:error, :skip, :skipped).none?
            completed || deferred
          end

          def tick_state
            @tick_state ||= Legion::Extensions::Tick::Helpers::State.new
          end
        end
      end
    end
  end
end
