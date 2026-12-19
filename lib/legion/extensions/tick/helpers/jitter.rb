# frozen_string_literal: true

require 'digest/sha2'
require 'legion/settings'
require 'legion/settings/helper'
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
            defaults = Legion::Extensions::Tick.default_settings
            config = Legion::Settings::DeepMerge.merge_defaults(defaults: defaults, settings: settings)
            ratio = config[:jitter_ratio]
            cap = config[:jitter_cap]
            raise ArgumentError, 'tick.jitter_ratio must be a fraction' unless Legion::Extensions::Tick::Helpers::Timing.fraction?(value: ratio)
            unless cap.is_a?(Integer) && cap.between?(1, defaults[:jitter_cap])
              raise ArgumentError, "tick.jitter_cap must be an integer from 1 to #{defaults[:jitter_cap]}"
            end

            maximum = [interval_seconds * ratio, cap].min.to_i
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
