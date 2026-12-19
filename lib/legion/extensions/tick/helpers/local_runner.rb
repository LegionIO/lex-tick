# frozen_string_literal: true

module Legion
  module Extensions
    module Tick
      module Helpers
        # Keep policy methods inherited so the runner builder cannot register
        # them as business operations when it inspects singleton methods.
        module LocalRunner
          def remote_invocable?(**) = false

          def skip_routes(**)
            public_instance_methods(false)
          end
        end
      end
    end
  end
end
