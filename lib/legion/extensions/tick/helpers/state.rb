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
            @journal_lock = Mutex.new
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
            @journal_lock.synchronize do
              @tick_count += 1
              @pending_journal = nil
            end
            @phase_results = {}
            @current_phase = nil
          end

          def transition_to(new_mode:, history_limit: settings[:mode_history_limit], **)
            return if new_mode == @mode

            raise ArgumentError, 'invalid tick mode' unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(new_mode)

            Legion::Extensions::Tick::Helpers::Timing.validate_history_limit!(limit: history_limit)
            @journal_lock.synchronize do
              @pending_journal = nil
              @mode = new_mode
            end
            @mode_history << { mode: new_mode, at: Time.now.utc }
            excess = @mode_history.size - history_limit
            @mode_history.shift(excess) if excess.positive?
          end

          def record_dream_completed(**)
            @journal_lock.synchronize { complete_journal! }
          end

          def record_dream_deferred(awaiting_journal: false, **)
            # Back off even if the owner rejects the proposed entry or stops
            # before appending it. Only this host's current tick can be credited.
            @journal_lock.synchronize do
              @pending_journal = awaiting_journal ? { tick: @tick_count, previous: @last_dream_deferred_at } : nil
              @last_dream_deferred_at = Time.now.utc
            end
          end

          def awaiting_dream?(tick_number:, **)
            @journal_lock.synchronize { current_journal?(tick_number: tick_number) }
          end

          def acknowledge_dream!(tick_number:, **)
            @journal_lock.synchronize do
              return false unless current_journal?(tick_number: tick_number)

              @last_dream_deferred_at = @pending_journal.fetch(:previous)
              complete_journal!
              true
            end
          end

          def restore_idle_clock(clock:, **)
            return { success: false, reason: :already_active } unless pristine?
            return { success: false, reason: :invalid_clock } unless Legion::Extensions::Tick::Helpers::Timing.valid_idle_clock?(clock: clock)

            mode = Legion::Extensions::Tick::Helpers::Timing::IDLE_MODES.fetch(clock[:mode])
            times = Legion::Extensions::Tick::Helpers::Timing.idle_times(clock: clock)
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

          def complete_journal!
            @pending_journal = nil
            @last_dream_completed_at = Time.now.utc
          end

          def current_journal?(tick_number:)
            @mode == :dormant && tick_number.is_a?(Integer) && @tick_count == tick_number && @pending_journal&.fetch(:tick) == tick_number
          end

          def pristine?
            @mode == :dormant && @tick_count.zero? && @mode_history.one? && @current_phase.nil? && @phase_results.empty? &&
              @last_signal_at.nil? && @last_high_salience_at.nil? && @last_dream_completed_at.nil? && @last_dream_deferred_at.nil?
          end
        end
      end
    end
  end
end
