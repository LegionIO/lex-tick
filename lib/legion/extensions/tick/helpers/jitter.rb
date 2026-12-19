# frozen_string_literal: true

require 'digest/sha2'
require 'legion/settings'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Jitter
          # This module is also callable without an actor receiver.
          extend Legion::Settings::Helper

          MAX_JITTER_CAP = 900

          module_function

          # Ruby randomizes String#hash across processes. A stable digest
          # preserves the initial offset for the same task after a restart.
          def deterministic_jitter(task_name:, interval_seconds:, **)
            maximum = [interval_seconds * 0.1, MAX_JITTER_CAP].min.to_i
            return 0 if maximum < 1

            Digest::SHA256.hexdigest(task_name.to_s).to_i(16) % maximum
          end

          def jitter_enabled?(**)
            value = settings[:jitter_enabled]
            return value if [true, false].include?(value)

            Legion::Extensions::Tick.default_settings[:jitter_enabled]
          end
        end
      end
    end
  end
end
