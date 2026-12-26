# frozen_string_literal: true

require 'legion/extensions/tick/helpers/constants'
require 'legion/extensions/tick/helpers/dream_clock'
require 'legion/extensions/tick/helpers/timing'

module Legion
  module Extensions
    module Tick
      module Helpers
        class State
          # The orchestrator can be mixed into a client or a GAIA runner host.
          # This receiver always belongs to the Tick extension.
          include Legion::Settings::Helper

          attr_reader :mode, :tick_count, :last_signal_at, :last_high_salience_at, :phase_results, :current_phase, :mode_history

          def initialize(mode: :dormant, **)
            raise ArgumentError, 'invalid tick mode' unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(mode)

            @mode = mode
            @tick_count = 0
            @last_signal_at = nil
            @last_high_salience_at = nil
            @dream_clock = Legion::Extensions::Tick::Helpers::DreamClock.new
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
            @dream_clock.advance!
            @last_signal_at = Time.now.utc
            @last_high_salience_at = @last_signal_at if high_salience
            # A fresh input wins a tie at the saved clock's microsecond
            # precision. Preserve completed backoff independently.
            @dream_clock.defer!(at: nil) if last_dream_deferred_at&.floor(6) == @last_signal_at.floor(6)
          end

          def record_phase(phase:, result:, **)
            @current_phase = phase
            @phase_results[phase] = result
          end

          def increment_tick(**)
            @dream_clock.advance!
            @tick_count += 1
            @phase_results = {}
            @current_phase = nil
          end

          def transition_to(new_mode:, history_limit: settings[:mode_history_limit], **)
            raise ArgumentError, 'invalid tick mode' unless Legion::Extensions::Tick::Helpers::Constants::MODES.include?(new_mode)

            return @dream_clock.advance!(invalidate: false) if new_mode == @mode

            Legion::Extensions::Tick::Helpers::Timing.validate_history_limit!(limit: history_limit)
            @dream_clock.advance!
            @mode = new_mode
            @mode_history << { mode: new_mode, at: Time.now.utc }
            excess = @mode_history.size - history_limit
            @mode_history.shift(excess) if excess.positive?
          end

          def record_dream_completed(**)
            @dream_clock.complete!(at: Time.now.utc)
          end

          def record_dream_deferred(awaiting_journal: false, **)
            # Back off even if the owner rejects the proposed entry or stops
            # before appending it. Only this host's current tick can be credited.
            @dream_clock.defer!(at: Time.now.utc, tick: awaiting_journal ? @tick_count : nil)
          end

          def last_dream_completed_at(**) = @dream_clock.times.first
          def last_dream_deferred_at(**) = @dream_clock.times.last

          # One consistent receipt pair. A caller that needs both backoffs
          # must read this once so a concurrent journal commit cannot land
          # between separate reads.
          def last_dream_receipts(**) = @dream_clock.times

          def awaiting_dream?(tick_number:, **)
            @mode == :dormant && @tick_count == tick_number && @dream_clock.awaiting?(tick: tick_number)
          end

          def acknowledge_dream!(tick_number:, **, &)
            return false unless awaiting_dream?(tick_number: tick_number)

            @dream_clock.acknowledge!(tick: tick_number, &)
          end

          def idle_clock(**)
            return unless @last_signal_at && Legion::Extensions::Tick::Helpers::Timing::IDLE_MODES.value?(@mode)

            times = [@last_signal_at, @last_high_salience_at, *@dream_clock.times]
            clock = { mode: @mode.name }
            Legion::Extensions::Tick::Helpers::Timing::IDLE_TIMES.each_with_index do |key, index|
              time = times[index]
              clock[key] = time && Legion::Extensions::Tick::Helpers::Timing.microseconds(time: time)
            end
            clock
          end

          def restore_idle_clock(clock:, **)
            return { success: false, reason: :already_active } unless pristine?
            return { success: false, reason: :invalid_clock } unless Legion::Extensions::Tick::Helpers::Timing.valid_idle_clock?(clock: clock)

            mode = Legion::Extensions::Tick::Helpers::Timing::IDLE_MODES.fetch(clock[:mode])
            times = Legion::Extensions::Tick::Helpers::Timing.idle_times(clock: clock)
            @last_signal_at, @last_high_salience_at, completed, deferred = times
            @dream_clock = Legion::Extensions::Tick::Helpers::DreamClock.new(completed: completed, deferred: deferred)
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
            completed = last_dream_completed_at
            return Float::INFINITY unless completed

            Time.now.utc - completed
          end

          def seconds_since_dream_deferred(**)
            deferred = last_dream_deferred_at
            return Float::INFINITY unless deferred

            Time.now.utc - deferred
          end

          def to_h(**)
            completed, deferred = @dream_clock.times
            {
              mode:                    @mode,
              tick_count:              @tick_count,
              current_phase:           @current_phase,
              last_signal_at:          @last_signal_at,
              last_high_salience_at:   @last_high_salience_at,
              last_dream_completed_at: completed,
              last_dream_deferred_at:  deferred,
              phases_completed:        @phase_results.keys
            }
          end

          private

          def pristine?
            @mode == :dormant && @tick_count.zero? && @mode_history.one? && @current_phase.nil? && @phase_results.empty? &&
              @last_signal_at.nil? && @last_high_salience_at.nil? && @dream_clock.times.all?(&:nil?)
          end
        end
      end
    end
  end
end
