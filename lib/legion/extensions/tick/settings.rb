# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      def self.default_settings(**)
        { heartbeat_interval: 1, jitter_enabled: true }
      end
    end
  end
end
