# frozen_string_literal: true

require 'legion/settings/helper'

# Supply only the interface that the host provides before discovering a LEX.
# The scheduler records the requested cadence. Tests control when it fires.
module Legion
  module Extensions
    module Helpers
      module Lex
        include Legion::Logging::Helper
        include Legion::Settings::Helper

        def self.included(base)
          base.extend(base) if base.instance_of?(Module)
        end
      end
    end

    module Definitions
      def definition(function, **options)
        (@definitions ||= {})[function] = options
      end

      def definition_for(function)
        @definitions.fetch(function)
      end
    end

    module Actors
      class Every
        include Legion::Logging::Helper
        include Legion::Settings::Helper

        attr_reader :schedule

        def self.enabled = true
        def self.options = @options ||= {}

        %i[run_now check_subtask remote_invocable generate_task use_runner].each do |name|
          define_singleton_method(name) { |value| options[name] = value }
        end

        def initialize(**)
          @schedule = { interval: time, delay: delay }
        end

        def runner(**)
          yield function
        end

        def cancel(**)
          @schedule = nil
        end
      end
    end
  end
end
