# frozen_string_literal: true

require 'legion/settings'
require 'legion/settings/helper'
require 'legion/settings/deep_merge'
require 'legion/extensions/tick/settings'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Timing
          extend Legion::Settings::Helper

          WINDOWS = %i[active_timeout sentinel_timeout dream_idle_threshold sentinel_to_dream_threshold dream_backoff_interval].freeze

          # Standalone clients can run before discovery installs defaults.
          # Freeze only the copied policy, never the operator's settings.
          def self.current(**)
            defaults = Legion::Extensions::Tick.default_settings
            configured = settings
            raise ArgumentError, 'extensions.tick must be a hash' unless configured.is_a?(Hash)

            policy = Legion::Settings::DeepMerge.merge_defaults(defaults: defaults, settings: configured)
            WINDOWS.each do |key|
              value = policy[key]
              raise ArgumentError, "tick.#{key} must be positive finite seconds" unless seconds?(value: value)
            end

            threshold = policy[:high_salience_threshold]
            raise ArgumentError, 'tick.high_salience_threshold must be a fraction' unless fraction?(value: threshold)

            mode_history_limit(timing: policy)
            validate_budgets!(budgets: policy[:tick_budgets], ceilings: defaults[:tick_budgets])
            policy[:tick_budgets].freeze
            policy.freeze
          end

          # Direct state changes and emergencies only need the retention policy.
          def self.mode_history_limit(timing: nil, **)
            config = timing || settings
            raise ArgumentError, 'extensions.tick must be a hash' unless config.is_a?(Hash)

            limit = config.fetch(:mode_history_limit) { Legion::Extensions::Tick.default_settings[:mode_history_limit] }
            raise ArgumentError, 'tick.mode_history_limit must be a positive integer' unless limit.is_a?(Integer) && limit.positive?

            limit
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

          def self.validate_budgets!(budgets:, ceilings:, **)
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
