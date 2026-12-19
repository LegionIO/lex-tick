# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      def self.default_settings(**)
        {
          heartbeat_interval:          1,
          jitter_enabled:              true,
          jitter_ratio:                0.1,
          jitter_cap:                  900,
          active_timeout:              300,
          sentinel_timeout:            3600,
          dream_idle_threshold:        1800,
          sentinel_to_dream_threshold: 600,
          dream_backoff_interval:      1800,
          high_salience_threshold:     0.7,
          mode_history_limit:          50,
          tick_budgets:                { dormant: 0.2, dormant_active: 5.0, sentinel: 0.5, full_active: 5.0 }
        }
      end
    end
  end
end
