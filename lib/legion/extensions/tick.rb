# frozen_string_literal: true

require 'legion/extensions/tick/version'
require 'legion/extensions/tick/helpers/constants'
require 'legion/extensions/tick/helpers/jitter'
require 'legion/extensions/tick/helpers/state'
require 'legion/extensions/tick/runners/orchestrator'

module Legion
  module Extensions
    module Tick
      # The standalone client runs without the optional LegionIO host.
      extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

      def self.default_settings(**)
        { heartbeat_interval: 1, jitter_enabled: true }
      end

      def self.transport_required?(**) = false
      def self.skills_required?(**) = false
      def self.remote_invocable?(**) = false
      def self.mcp_tools?(**) = false
      def self.mcp_tools_deferred?(**) = false
      def self.sticky_tools?(**) = false
    end
  end
end
