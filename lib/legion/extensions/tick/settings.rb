# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Tick
      # Operators can reduce these bounds, but cannot extend them.
      MAX_JITTER_SECONDS = 900
      TICK_BUDGET_CEILINGS = { dormant: 0.2, dormant_active: 5.0, sentinel: 0.5, full_active: 5.0 }.freeze

      def self.default_settings(**)
        {
          enabled:                     true,
          heartbeat_interval:          1,
          jitter_enabled:              true,
          jitter_ratio:                0.1,
          jitter_cap:                  MAX_JITTER_SECONDS,
          active_timeout:              300,
          sentinel_timeout:            3600,
          dream_idle_threshold:        1800,
          sentinel_to_dream_threshold: 600,
          dream_backoff_interval:      1800,
          dream_retry_interval:        300,
          high_salience_threshold:     0.7,
          mode_history_limit:          50,
          tick_budgets:                TICK_BUDGET_CEILINGS.dup
        }
      end
    end
  end
end

# Clients and GAIA can load Tick before extension discovery. Register once so
# the loader preserves operator overrides and replays missing defaults on reload.
Legion::Settings.get.load_module_settings(extensions: { tick: Legion::Extensions::Tick.default_settings })
