# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      module Helpers
        module Heartbeat
          # A standalone installation can load GAIA settings without a running agent.
          def self.agent?(**)
            defined?(Legion::Gaia) && Legion::Gaia.respond_to?(:heartbeat) &&
              Legion::Gaia.started? && !Legion::Gaia.router_mode?
          end

          # Inherit this hook so the builder does not list it as a job.
          def skip_routes(**) = [:heartbeat]
        end
      end
    end
  end
end
