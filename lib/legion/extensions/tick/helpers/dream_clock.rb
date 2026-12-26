# frozen_string_literal: true

require 'concurrent/atomic/atomic_reference'

module Legion
  module Extensions
    module Tick
      module Helpers
        # The scheduler records attempts in order. A storage callback may
        # finish later, but it can update only the receipt it took.
        class DreamClock
          def initialize(completed: nil, deferred: nil, **)
            @pending = Concurrent::AtomicReference.new
            @attempts = Concurrent::AtomicReference.new([receipt(completed: completed), receipt(deferred: deferred)].freeze)
          end

          def times(**) = timestamps(@attempts.get)

          def complete!(at:, **)
            append(receipt(completed: at))
          end

          def defer!(at:, tick: nil, **)
            attempt = receipt(deferred: at, tick: tick)
            append(attempt)
            @pending.set(attempt) if tick
          end

          def advance!(invalidate: true, **)
            raise ThreadError, 'cannot change tick state inside a journal commit' if @attempts.get.any? { |item| item.get[:writer].equal?(Thread.current) }

            @pending.set(nil) if invalidate
          end

          def awaiting?(tick:, **)
            tick.is_a?(Integer) && @pending.get&.get&.fetch(:tick, nil) == tick
          end

          def acknowledge!(tick:, **)
            pending = @pending.get
            offer = pending&.get
            return false unless tick.is_a?(Integer) && offer && offer[:tick] == tick && !offer[:writer]
            return false unless pending.compare_and_set(offer, offer.merge(writer: Thread.current).freeze)

            begin
              at = Time.now.utc
              previous = timestamps(@attempts.get.drop(1)).last
              return false unless @pending.get.equal?(pending)

              committed = !block_given? || yield(at, previous).equal?(true)
            ensure
              pending.set(committed ? { completed: at }.freeze : offer)
            end
          end

          private

          def receipt(**state)
            Concurrent::AtomicReference.new(state.freeze)
          end

          def timestamps(attempts)
            completed = deferred = nil
            attempts.reverse_each do |item|
              attempt = item.get
              if attempt.key?(:completed)
                completed = attempt[:completed]
              else
                deferred = attempt[:deferred]
              end
            end
            [completed, deferred]
          end

          def append(attempt)
            advance!
            # Keep only the latest settled timestamps and receipts still in
            # storage. A late completion cannot erase the next deferral.
            previous = @attempts.get.uniq do |item|
              state = item.get
              next item.object_id if state[:writer]

              state.key?(:completed) ? :completed : :deferred
            end
            @attempts.set([attempt, *previous].freeze)
          end
        end
      end
    end
  end
end
