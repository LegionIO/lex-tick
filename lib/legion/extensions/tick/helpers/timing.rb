# frozen_string_literal: true

require 'legion/extensions/tick/settings'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Timing
          WINDOWS = %i[active_timeout sentinel_timeout dream_idle_threshold sentinel_to_dream_threshold dream_backoff_interval dream_retry_interval].freeze
          IDLE_MODES = { 'dormant' => :dormant, 'sentinel' => :sentinel, 'full_active' => :full_active }.freeze
          IDLE_TIMES = %i[last_signal_at last_high_salience_at last_dream_completed_at last_dream_deferred_at].freeze

          # These instance methods belong to a client or an individual GAIA
          # host. They are inherited helpers, outside the runner job catalog.
          def idle_clock(**)
            return if is_a?(Module) || @mode_forced

            tick_state.idle_clock
          end

          def restore_idle_clock(clock:, **)
            return { success: false, reason: :already_active } if is_a?(Module) || @mode_forced

            result = tick_state.restore_idle_clock(clock: clock)
            if result[:success]
              log.debug { "[tick] action=restore_idle_clock status=restored mode=#{tick_state.mode}" }
            elsif result[:reason] == :invalid_clock
              log.warn '[tick] action=restore_idle_clock status=rejected reason=invalid_clock'
            end
            result
          end

          # The host revalidates the scope and appends the journal entry.
          # Keep the acknowledgment off the shared runner and job catalog.
          def awaiting_dream?(tick_number:, **)
            return false if is_a?(Module) || @mode_forced

            tick_state.awaiting_dream?(tick_number: tick_number)
          end

          def acknowledge_dream!(tick_number:, **)
            if is_a?(Module) || @mode_forced
              log.debug { '[tick] action=acknowledge status=refused reason=stale_dream' }
              return { success: false, reason: :stale_dream }
            end

            reason = :stale_dream
            accepted = tick_state.acknowledge_dream!(tick_number: tick_number) do |at, previous|
              next true unless block_given?

              clock = idle_clock
              next false unless awaiting_dream?(tick_number: tick_number)

              reason = :journal_rejected
              next false unless clock

              timing = Legion::Extensions::Tick::Helpers::Timing
              clock[:last_dream_completed_at] = timing.microseconds(time: at)
              clock[:last_dream_deferred_at] = previous && timing.microseconds(time: previous)
              yield clock.freeze
            end
            unless accepted
              if reason == :journal_rejected
                log.warn '[tick] action=acknowledge status=deferred reason=journal_rejected'
              else
                log.debug { '[tick] action=acknowledge status=refused reason=stale_dream' }
              end
              return { success: false, reason: reason }
            end

            log.info "[tick] action=acknowledge tick=#{tick_number} status=completed"
            { success: true, status: :completed }
          end

          def self.microseconds(time:, **)
            (time.to_i * 1_000_000) + time.usec
          end

          def self.valid_idle_clock?(clock:, now: Time.now.utc, **)
            return false unless clock.is_a?(Hash) && clock.size == IDLE_TIMES.size + 1
            return false unless clock.key?(:mode) && IDLE_MODES.key?(clock[:mode]) && IDLE_TIMES.all? { |key| clock.key?(key) }
            return false unless clock[:last_signal_at].is_a?(Integer)

            latest = microseconds(time: now)
            return false unless clock.values_at(*IDLE_TIMES).compact.all? { |value| value.is_a?(Integer) && value.between?(0, latest) }

            clock[:last_high_salience_at].nil? || clock[:last_high_salience_at] <= clock[:last_signal_at]
          end

          def self.dream_threshold(mode:, timing:, **)
            mode == :sentinel ? timing[:sentinel_to_dream_threshold] : timing[:dream_idle_threshold]
          end
          private_class_method :dream_threshold

          def self.idle_times(clock:, **)
            clock.values_at(*IDLE_TIMES).map { |value| Time.at(0, value, :microsecond).utc if value }
          end

          # A deferred review already passed the idle threshold. A new signal
          # starts a new idle window, and a later completion supersedes the retry.
          def self.retry_pending?(signal:, completed:, deferred:, **)
            deferred && (!signal || deferred >= signal) && (!completed || deferred > completed)
          end
          private_class_method :retry_pending?

          def self.sentinel_expired?(mode:, idle:, timing:, **)
            mode == :sentinel && idle >= timing[:sentinel_timeout]
          end
          private_class_method :sentinel_expired?

          # A past eligibility timestamp cannot skip an outstanding transition.
          # Inspect a saved clock without restoring it onto a live host.
          def self.dream_transition_pending?(clock:, timing:, now: Time.now.utc, **)
            return false unless valid_idle_clock?(clock: clock, now: now)

            validate!(settings: timing)
            mode = IDLE_MODES.fetch(clock[:mode])
            idle = now - Time.at(0, clock[:last_signal_at], :microsecond)
            mode == :full_active || sentinel_expired?(mode: mode, idle: idle, timing: timing)
          end

          # Earliest eligible instant under the current policy. A heartbeat
          # still has to advance any outstanding active or sentinel transition.
          def self.next_dream_at(clock:, timing:, now: Time.now.utc, **)
            return unless valid_idle_clock?(clock: clock, now: now)

            validate!(settings: timing)
            return unless timing[:enabled] == true

            mode = IDLE_MODES.fetch(clock[:mode])
            signal, high, completed, deferred = idle_times(clock: clock)
            eligible = mode == :full_active ? (high || signal) + timing[:active_timeout] : signal
            eligible = [eligible, completed + timing[:dream_backoff_interval]].max if completed
            pending = retry_pending?(signal: signal, completed: completed, deferred: deferred)
            eligible = [eligible, deferred + timing[:dream_retry_interval]].max if pending

            unless mode == :dormant
              expires = signal + timing[:sentinel_timeout]
              sentinel = [eligible, signal + dream_threshold(mode: :sentinel, timing: timing)].max
              return sentinel if [now, sentinel].max < expires

              eligible = [eligible, expires].max
            end
            pending ? eligible : [eligible, signal + dream_threshold(mode: :dormant, timing: timing)].max
          end

          def self.validate!(settings:, **)
            raise ArgumentError, 'extensions.tick must be a hash' unless settings.is_a?(Hash)

            WINDOWS.each do |key|
              raise ArgumentError, "tick.#{key} must be positive finite seconds" unless seconds?(value: settings[key])
            end

            raise ArgumentError, 'tick.high_salience_threshold must be a fraction' unless fraction?(value: settings[:high_salience_threshold])

            validate_history_limit!(limit: settings[:mode_history_limit])
            validate_budgets!(budgets: settings[:tick_budgets])
            true
          end

          # Direct state changes and emergencies only need the retention limit.
          def self.validate_history_limit!(limit:, **)
            raise ArgumentError, 'tick.mode_history_limit must be a positive integer' unless limit.is_a?(Integer) && limit.positive?
          end

          # Calculate the target without changing the timestamps or consuming
          # the forced-mode override. The orchestrator owns those transitions.
          def self.next_mode(state:, activity:, timing:, dream_complete:, **)
            if state.mode == :full_active
              return active_idle_time(state: state) >= timing[:active_timeout] ? :sentinel : :full_active
            end
            return :full_active if activity[:high]
            return dream_complete ? :dormant : :dormant_active if state.mode == :dormant_active
            return :sentinel if state.mode == :dormant && activity[:present]

            idle = state.seconds_since_signal
            return :dormant if sentinel_expired?(mode: state.mode, idle: idle, timing: timing)

            dream_due?(state: state, timing: timing, idle: idle) ? :dormant_active : state.mode
          end

          def self.dream_due?(state:, timing:, idle:, **)
            threshold = dream_threshold(mode: state.mode, timing: timing)
            completed_at, deferred_at = state.last_dream_receipts
            now = Time.now.utc
            pending = retry_pending?(signal: state.last_signal_at, completed: completed_at, deferred: deferred_at)
            return false if idle < threshold && !(pending && state.last_signal_at && state.mode == :dormant)

            completed_elapsed = completed_at ? now - completed_at : Float::INFINITY
            return false if completed_elapsed < timing[:dream_backoff_interval]

            deferred_elapsed = deferred_at ? now - deferred_at : Float::INFINITY
            !pending || deferred_elapsed >= timing[:dream_retry_interval]
          end
          private_class_method :dream_due?

          def self.active_idle_time(state:, **)
            return state.seconds_since_high_salience if state.last_high_salience_at
            return state.seconds_since_signal if state.last_signal_at

            Float::INFINITY
          end

          def self.validate_budgets!(budgets:, **)
            ceilings = Legion::Extensions::Tick::TICK_BUDGET_CEILINGS
            raise ArgumentError, 'tick.tick_budgets must be a hash keyed by tick mode' unless budgets.is_a?(Hash) && (budgets.keys - ceilings.keys).empty?

            ceilings.each do |mode, maximum|
              value = budgets[mode]
              next if seconds?(value: value) && value <= maximum

              raise ArgumentError, "tick.tick_budgets.#{mode} must be positive and no greater than #{maximum} seconds"
            end
          end

          def self.seconds?(value:, **)
            value.is_a?(Numeric) && value.real? && value.to_f.finite? && value.to_f.positive?
          end

          def self.fraction?(value:, **)
            value.is_a?(Numeric) && value.real? && value.finite? && value.between?(0.0, 1.0)
          end
        end
      end
    end
  end
end
