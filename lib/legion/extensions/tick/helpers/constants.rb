# frozen_string_literal: true

require 'legion/extensions/tick/helpers/timing'

module Legion
  module Extensions
    module Tick
      module Helpers
        module Constants
          # Tick modes
          MODES = %i[dormant dormant_active sentinel full_active].freeze

          # 16 phases of a full active tick
          PHASES = %i[
            sensory_processing
            emotional_evaluation
            memory_retrieval
            knowledge_retrieval
            identity_entropy_check
            working_memory_integration
            procedural_check
            prediction_engine
            mesh_interface
            social_cognition
            theory_of_mind
            gut_instinct
            action_selection
            memory_consolidation
            homeostasis_regulation
            post_tick_reflection
          ].freeze

          # Phases for dream cycle (dormant_active mode)
          DREAM_PHASES = %i[
            memory_audit
            association_walk
            contradiction_resolution
            identity_entropy_check
            agenda_formation
            consolidation_commit
            knowledge_promotion
            dream_reflection
            partner_reflection
            dream_narration
          ].freeze

          # Which phases run in each mode
          MODE_PHASES = {
            dormant:        %i[memory_consolidation].freeze,
            dormant_active: DREAM_PHASES,
            sentinel:       %i[sensory_processing emotional_evaluation memory_retrieval prediction_engine memory_consolidation].freeze,
            full_active:    PHASES
          }.freeze

          # Only bounded, consumer-facing work belongs in the optional tick schedule.
          OPTIONAL_PHASES = {
            global_workspace: { mode: :full_active, after: :gut_instinct, requires: %i[sensory_processing].freeze }.freeze,
            metacognition:    { mode: :full_active, after: :post_tick_reflection, requires: %i[post_tick_reflection].freeze }.freeze
          }.freeze
          INCOMPLETE_PHASE_STATUSES = %i[
            error failed failure timeout no_handler skipped deferred unavailable no_result partial budget_skipped
          ].freeze

          EMERGENCY_TRIGGERS = %i[firmware_violation extinction_protocol].freeze

          module_function

          def phases_for_mode(mode:, enabled_optional_phases: [], **)
            validate_optional_phases(phases: enabled_optional_phases)
            phases = MODE_PHASES.fetch(mode, PHASES)
            return phases if enabled_optional_phases.empty?

            phases.each_with_object([]) do |phase, schedule|
              schedule << phase
              OPTIONAL_PHASES.each do |optional, contract|
                next unless contract[:mode] == mode && contract[:after] == phase

                schedule << optional if enabled_optional_phases.include?(optional)
              end
            end
          end

          def validate_optional_phases(phases:, **)
            raise ArgumentError, 'enabled_optional_phases must be an Array of phase symbols' unless phases.is_a?(Array)

            unsupported = phases - OPTIONAL_PHASES.keys
            raise ArgumentError, 'unsupported optional phases' unless unsupported.empty?
          end

          def tick_budget(mode:, **)
            budgets = Legion::Extensions::Tick::Helpers::Timing.current[:tick_budgets]
            budgets.fetch(mode, budgets[:full_active])
          end
        end
      end
    end
  end
end
