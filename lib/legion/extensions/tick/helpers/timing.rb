# frozen_string_literal: true

require 'legion/extensions/tick/settings'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Timing
          WINDOWS = %i[active_timeout sentinel_timeout dream_idle_threshold sentinel_to_dream_threshold dream_backoff_interval].freeze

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
