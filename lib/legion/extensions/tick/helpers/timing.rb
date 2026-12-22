# frozen_string_literal: true

require 'legion/extensions/tick/settings'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Timing
          WINDOWS = %i[active_timeout sentinel_timeout dream_idle_threshold sentinel_to_dream_threshold dream_backoff_interval].freeze
          IDLE_MODES = { 'dormant' => :dormant, 'sentinel' => :sentinel, 'full_active' => :full_active }.freeze
          IDLE_TIMES = %i[last_signal_at last_high_salience_at last_dream_completed_at last_dream_deferred_at].freeze

          # These instance methods belong to a client or an individual GAIA
          # host. They are inherited helpers, outside the runner job catalog.
          def idle_clock(**)
            return if is_a?(Module) || @mode_forced

            state = tick_state
            return unless state.last_signal_at && IDLE_MODES.value?(state.mode)

            clock = { mode: state.mode.name }
            IDLE_TIMES.each do |key|
              time = state.public_send(key)
              clock[key] = time && Legion::Extensions::Tick::Helpers::Timing.microseconds(time: time)
            end
            clock
          end

          def restore_idle_clock(clock:, **)
            return { success: false, reason: :already_active } if is_a?(Module) || @mode_forced

            tick_state.restore_idle_clock(clock: clock)
          end

          # The host revalidates the scope and appends the journal entry.
          # Keep the acknowledgment off the shared runner and job catalog.
          def acknowledge_dream(tick_number:, **)
            return { success: false, reason: :stale_dream } if is_a?(Module) || @mode_forced
            return { success: false, reason: :stale_dream } unless tick_state.acknowledge_dream!(tick_number: tick_number)

            { success: true, status: :completed }
          end

          def self.microseconds(time:, **)
            (time.to_i * 1_000_000) + time.usec
          end

          def self.valid_idle_clock?(clock:, **)
            return false unless clock.is_a?(Hash) && clock.size == IDLE_TIMES.size + 1
            return false unless clock.key?(:mode) && IDLE_MODES.key?(clock[:mode]) && IDLE_TIMES.all? { |key| clock.key?(key) }
            return false unless clock[:last_signal_at].is_a?(Integer)

            now = microseconds(time: Time.now.utc)
            return false unless clock.values_at(*IDLE_TIMES).compact.all? { |value| value.is_a?(Integer) && value.between?(0, now) }

            clock[:last_high_salience_at].nil? || clock[:last_high_salience_at] <= clock[:last_signal_at]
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
            return :dormant if state.mode == :sentinel && idle >= timing[:sentinel_timeout]

            threshold = state.mode == :sentinel ? timing[:sentinel_to_dream_threshold] : timing[:dream_idle_threshold]
            backoff = timing[:dream_backoff_interval]
            return state.mode if idle < threshold || state.seconds_since_dream_completed < backoff || state.seconds_since_dream_deferred < backoff

            :dormant_active
          end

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
