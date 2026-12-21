# frozen_string_literal: true

require 'digest/sha2'
require 'legion/extensions/tick/helpers/timing'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Jitter
          # This module is also callable without an actor receiver.
          extend Legion::Settings::Helper

          module_function

          # Ruby randomizes String#hash across processes. A stable digest
          # preserves the initial offset for the same task after a restart.
          def deterministic_jitter(task_name:, interval_seconds:, **)
            ratio = settings[:jitter_ratio]
            cap = settings[:jitter_cap]
            raise ArgumentError, 'tick.jitter_ratio must be a fraction' unless Legion::Extensions::Tick::Helpers::Timing.fraction?(value: ratio)
            unless cap.is_a?(Integer) && cap.between?(1, Legion::Extensions::Tick::MAX_JITTER_SECONDS)
              raise ArgumentError, "tick.jitter_cap must be an integer from 1 to #{Legion::Extensions::Tick::MAX_JITTER_SECONDS}"
            end

            maximum = [interval_seconds * ratio, cap].min.to_i
            return 0 if maximum < 1

            Digest::SHA256.hexdigest(task_name.to_s).to_i(16) % maximum
          end
        end
      end
    end
  end
end
