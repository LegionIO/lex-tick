# frozen_string_literal: true

require 'legion/extensions/tick/helpers/constants'
require 'legion/extensions/tick/helpers/timing'

module Legion
  module Extensions
    module Tick
      module Helpers
        class State
          # The orchestrator can be mixed into a client or a GAIA runner host.
          # This receiver always belongs to the Tick extension.
          include Legion::Settings::Helper

          attr_reader :mode, :tick_count, :last_signal_at, :last_high_salience_at, :last_dream_completed_at,
                      :last_dream_deferred_at, :phase_results, :current_phase, :mode_history

          def initialize(mode: :dormant, **)
            raise ArgumentError, 'invalid tick mode' unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(mode)

            @mode = mode
            @tick_count = 0
            @last_signal_at = nil
            @last_high_salience_at = nil
            @last_dream_completed_at = nil
            @last_dream_deferred_at = nil
            @phase_results = {}
            @current_phase = nil
            @mode_history = [{ mode: mode, at: Time.now.utc }]
          end

          def record_signal(salience: 0.0, source_type: nil, **)
            threshold = settings[:high_salience_threshold]
            raise ArgumentError, 'tick.high_salience_threshold must be a fraction' unless Legion::Extensions::Tick::Helpers::Timing.fraction?(value: threshold)

            record_activity(high_salience: source_type == :human_direct || salience >= threshold)
          end

          # The orchestrator classifies the batch once under the tick's policy.
          def record_activity(high_salience:, **)
            @last_signal_at = Time.now.utc
            @last_high_salience_at = @last_signal_at if high_salience
          end

          def record_phase(phase:, result:, **)
            @current_phase = phase
            @phase_results[phase] = result
          end

          def increment_tick(**)
            @tick_count += 1
            @phase_results = {}
            @current_phase = nil
          end

          def transition_to(new_mode:, history_limit: settings[:mode_history_limit], **)
            return if new_mode == @mode

            raise ArgumentError, 'invalid tick mode' unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(new_mode)

            Legion::Extensions::Tick::Helpers::Timing.validate_history_limit!(limit: history_limit)
            @mode = new_mode
            @mode_history << { mode: new_mode, at: Time.now.utc }
            excess = @mode_history.size - history_limit
            @mode_history.shift(excess) if excess.positive?
          end

          def record_dream_completed(**)
            @last_dream_completed_at = Time.now.utc
          end

          def record_dream_deferred(**)
            @last_dream_deferred_at = Time.now.utc
          end

          def restore_idle_clock(clock:, **)
            return { success: false, reason: :already_active } unless pristine?
            return { success: false, reason: :invalid_clock } unless Legion::Extensions::Tick::Helpers::Timing.valid_idle_clock?(clock: clock)

            mode = Legion::Extensions::Tick::Helpers::Timing::IDLE_MODES.fetch(clock[:mode])
            times = clock.values_at(*Legion::Extensions::Tick::Helpers::Timing::IDLE_TIMES).map do |value|
              Time.at(0, value, :microsecond).utc unless value.nil?
            end
            @last_signal_at, @last_high_salience_at, @last_dream_completed_at, @last_dream_deferred_at = times
            @mode = mode
            @mode_history.first[:mode] = mode
            { success: true }
          end

          def seconds_since_signal(**)
            return 0.0 unless @last_signal_at

            Time.now.utc - @last_signal_at
          end

          def seconds_since_high_salience(**)
            return 0.0 unless @last_high_salience_at

            Time.now.utc - @last_high_salience_at
          end

          def seconds_since_dream_completed(**)
            return Float::INFINITY unless @last_dream_completed_at

            Time.now.utc - @last_dream_completed_at
          end

          def seconds_since_dream_deferred(**)
            return Float::INFINITY unless @last_dream_deferred_at

            Time.now.utc - @last_dream_deferred_at
          end

          def to_h(**)
            {
              mode:                    @mode,
              tick_count:              @tick_count,
              current_phase:           @current_phase,
              last_signal_at:          @last_signal_at,
              last_high_salience_at:   @last_high_salience_at,
              last_dream_completed_at: @last_dream_completed_at,
              last_dream_deferred_at:  @last_dream_deferred_at,
              phases_completed:        @phase_results.keys
            }
          end

          private

          def pristine?
            @mode == :dormant && @tick_count.zero? && @mode_history.one? && @current_phase.nil? && @phase_results.empty? &&
              @last_signal_at.nil? && @last_high_salience_at.nil? && @last_dream_completed_at.nil? && @last_dream_deferred_at.nil?
          end
        end
      end
    end
  end
end
