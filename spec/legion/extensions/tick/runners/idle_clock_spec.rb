# frozen_string_literal: true

require 'legion/extensions/tick/client'
require 'legion/json'

RSpec.describe Legion::Extensions::Tick::Runners::Orchestrator, 'idle clock recovery' do
  let(:client) { Legion::Extensions::Tick::Client.new }
  let(:host) { Object.new.extend(described_class) }
  let(:start) { Time.utc(2026, 2, 1, 10, 15, 0, 123_456) }
  let(:micros) { (start.to_r * 1_000_000).to_i }
  let(:clock) do
    { mode: 'full_active', last_signal_at: micros, last_high_salience_at: micros, last_dream_completed_at: nil, last_dream_deferred_at: nil }
  end

  before { allow(Time).to receive(:now).and_return(start) }

  it 'reports each restored clock once, excludes timestamps and leaves an already active clock quiet' do
    expect(host.log).to receive(:warn).with('[tick] action=restore_idle_clock status=rejected reason=invalid_clock')
    expect(host.log).to receive(:debug).once do |&message|
      expect(message.call).to eq('[tick] action=restore_idle_clock status=restored mode=full_active')
    end
    expect(host.restore_idle_clock(clock: { note: 'private' })).to include(reason: :invalid_clock)
    expect(host.restore_idle_clock(clock: clock)).to include(success: true)
    expect(host.restore_idle_clock(clock: clock)).to include(reason: :already_active)
  end

  it 'keeps recovery off the shared runner, job and route surfaces' do
    helpers = %i[idle_clock restore_idle_clock awaiting_dream? acknowledge_dream!]
    expect(described_class.instance_methods(false) & helpers).to be_empty
    expect(described_class.methods(false) & helpers).to be_empty
    expect(described_class.idle_clock).to be_nil
    expect(described_class.restore_idle_clock(clock: clock)).to include(success: false)
    expect(described_class.awaiting_dream?(tick_number: 1)).to be(false)
    expect(described_class.acknowledge_dream!(tick_number: 1)).to eq(success: false, reason: :stale_dream)
    expect(client.idle_clock).to be_nil
    client.execute_tick
    expect(client.idle_clock).to be_nil
  end

  describe '#acknowledge_dream!' do
    let(:context) { { identity: 'reader', context_key: 'project', dream: { identity: 'reader', scope: 'opaque' } } }
    let(:narration) { { status: :completed, success: true, meaningful: true } }
    let(:handlers) do
      {
        memory_audit:         ->(**) { { status: :skipped, reason: :no_relevant_query } },
        consolidation_commit: ->(**) { { status: :deferred, reason: :background_consolidation_actor } },
        knowledge_promotion:  ->(**) { { status: :unavailable, reason: :private_promotion_unsupported } },
        dream_narration:      ->(**) { narration }
      }
    end

    def scoped_tick(**overrides)
      host.set_mode(mode: :dormant_active)
      host.execute_tick(**context, phase_handlers: handlers, **overrides)
    end

    it 'holds a scoped asynchronous narration until the journal is actually recorded' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      dream = context[:dream].merge(defer: -> { raise 'only the host can prepare work' })
      deferred = { status: :deferred, reason: :pending_journal, meaningful: false }
      result = scoped_tick(dream: dream, phase_handlers: { dream_narration: ->(**) { deferred } })
      number = result.fetch(:tick_number)
      expect(result.dig(:results, :dream_narration)).to eq(deferred)
      expect(result).not_to have_key(:dream)
      2.times { expect(host.awaiting_dream?(tick_number: number)).to be(true) }
      expect(host.awaiting_dream?(tick_number: number - 1)).to be(false)
      expect(host.awaiting_dream?(tick_number: number.to_f)).to be(false)
      expect(host.idle_clock).to include(last_dream_completed_at: nil, last_dream_deferred_at: micros)
      expect(client.restore_idle_clock(clock: host.idle_clock)).to eq(success: true)
      expect(client.awaiting_dream?(tick_number: number)).to be(false)
      expect(host.acknowledge_dream!(tick_number: number)).to include(success: true)
      expect(host.awaiting_dream?(tick_number: number)).to be(false)
    end

    it 'rejects an untrusted marker, mismatched scope, errors and unrelated deferred phases' do
      marker = -> {}
      deferred = { status: :deferred, reason: :pending_journal }
      options = [[true, deferred], [nil, deferred], [marker, deferred.merge(reason: :budget)],
                 [marker, deferred.merge(error: :unavailable)], [marker, deferred.merge(success: false)]]
      options.each do |callback, response|
        dream = context[:dream].merge(defer: callback)
        number = scoped_tick(dream: dream, phase_handlers: { dream_narration: ->(**) { response } }).fetch(:tick_number)
        expect(host.awaiting_dream?(tick_number: number)).to be(false)
      end
      dream = context[:dream].merge(identity: 'someone-else', defer: marker)
      number = scoped_tick(dream: dream, phase_handlers: { dream_narration: ->(**) { deferred } }).fetch(:tick_number)
      expect(host.awaiting_dream?(tick_number: number)).to be(false)
    end

    it 'credits only the current journal once without relabeling maintenance or exporting a pending receipt' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      result = scoped_tick
      expect(result).to include(scheduled_mode: :dormant_active, mode: :dormant)
      expect(result).not_to have_key(:dream)
      expect(host.idle_clock).to eq(clock.merge(mode: 'dormant', last_dream_deferred_at: micros))
      number = result.fetch(:tick_number)
      expect(client.acknowledge_dream!(tick_number: number)).to eq(success: false, reason: :stale_dream)
      expect(host.acknowledge_dream!(tick_number: number - 1)).to eq(success: false, reason: :stale_dream)
      expect(host.acknowledge_dream!(tick_number: number.to_f)).to eq(success: false, reason: :stale_dream)
      expect(host.acknowledge_dream!(tick_number: number)).to eq(success: true, status: :completed)
      expect(host.acknowledge_dream!(tick_number: number)).to eq(success: false, reason: :stale_dream)
      expect(result.dig(:results, :consolidation_commit, :status)).to eq(:deferred)
      expect(host.idle_clock).to eq(clock.merge(mode: 'dormant', last_dream_completed_at: micros))
      expect(client.restore_idle_clock(clock: host.idle_clock)).to eq(success: true)
      expect(client.idle_transition).to include(due: false)
    end

    it 'leaves a stale delivery deferred and preserves the earlier backoff after a later accepted journal' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      stale = scoped_tick
      allow(Time).to receive(:now).and_return(start + 10)
      accepted = scoped_tick
      expect(host.acknowledge_dream!(tick_number: stale.fetch(:tick_number))).to include(success: false)
      expect(host.acknowledge_dream!(tick_number: accepted.fetch(:tick_number))).to include(success: true)
      expect(host.idle_clock).to include(last_dream_deferred_at: micros, last_dream_completed_at: micros + 10_000_000)
    end

    it 'credits only one of two competing acknowledgments without carrying the receipt into a new mode' do
      number = scoped_tick.fetch(:tick_number)
      calls = Array.new(2) { Thread.new { host.acknowledge_dream!(tick_number: number).fetch(:success) } }
      expect(calls.map(&:value)).to contain_exactly(true, false)
      pending = scoped_tick.fetch(:tick_number)
      host.evaluate_mode_transition(emergency: :firmware_violation)
      expect(host.acknowledge_dream!(tick_number: pending)).to include(success: false)
    end

    it 'publishes the clock passed to storage only after the exact receipt commits' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      scoped_tick
      allow(Time).to receive(:now).and_return(start + 5)
      tick = scoped_tick.fetch(:tick_number)
      before = host.idle_clock
      saved = nil
      result = host.acknowledge_dream!(tick_number: tick) do |clock|
        expect(clock).to be_frozen
        expect(clock).to include(last_dream_deferred_at: micros, last_dream_completed_at: micros + 5_000_000)
        expect(host.idle_clock).to eq(before)
        expect(host.acknowledge_dream!(tick_number: tick) { raise 'duplicate' }).to include(success: false)
        saved = clock
        allow(Time).to receive(:now).and_return(start + 15)
        true
      end
      expect(result).to eq(success: true, status: :completed)
      expect(host.idle_clock).to eq(saved)
      expect(host.acknowledge_dream!(tick_number: tick) { raise 'replay' }).to include(success: false)
    end

    it 'leaves deferred timing unchanged on missing, rejected and interrupted writes' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      tick = scoped_tick.fetch(:tick_number)
      expect(host.log).to receive(:warn).with(a_string_including('action=acknowledge', 'reason=journal_rejected')).exactly(3).times.ordered
      expect(host.log).to receive(:info).with(a_string_including('action=acknowledge', 'status=completed')).once.ordered
      pending = host.idle_clock
      [nil, false, { recorded: false }].each do |decision|
        expect(host.acknowledge_dream!(tick_number: tick) { decision }).to eq(success: false, reason: :journal_rejected)
        expect(host.idle_clock).to eq(pending)
      end
      failure = IOError.new('interrupted storage')
      expect { host.acknowledge_dream!(tick_number: tick) { raise failure } }.to(raise_error { |error| expect(error).to equal(failure) })
      expect(host.idle_clock).to eq(pending)
      expect(host.acknowledge_dream!(tick_number: tick) { true }).to include(success: true)
    end

    it 'rejects a durable write before the first signal without consuming an otherwise valid receipt' do
      tick = scoped_tick.fetch(:tick_number)
      result = host.acknowledge_dream!(tick_number: tick) { raise 'no clock to save' }
      expect(result).to eq(success: false, reason: :journal_rejected)
      expect(host.awaiting_dream?(tick_number: tick)).to be(true)
      expect(host.acknowledge_dream!(tick_number: tick)).to eq(success: true, status: :completed)
    end

    it 'accepts fresh signals on the same host during storage and preserves the original journal success' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      tick = scoped_tick.fetch(:tick_number)
      competing = nil
      signal = Queue.new
      result = host.acknowledge_dream!(tick_number: tick) do |clock|
        expect(host.awaiting_dream?(tick_number: tick)).to be(true)
        allow(Time).to receive(:now).and_return(start + 10)
        competing = Thread.new do
          signal << host.acknowledge_dream!(tick_number: tick) { raise 'duplicate write' }
          signal << host.execute_tick(signals: [{ source_type: :human_direct }])
        end
        expect(signal.pop(timeout: 2)).to include(success: false)
        expect(signal.pop(timeout: 2)).to include(tick_number: tick + 1, mode: :full_active)
        expect(client.execute_tick).to include(tick_number: 1)
        expect(host.awaiting_dream?(tick_number: tick)).to be(false)
        expect(host.tick_status.fetch(:tick_count)).to eq(tick + 1)
        expect(host.idle_clock).not_to eq(clock)
        true
      end
      expect(result).to include(success: true)
      competing.value
      expect(host.idle_clock).to eq(clock.merge(last_dream_completed_at: micros, last_signal_at: micros + 10_000_000,
                                                last_high_salience_at: micros + 10_000_000))
    end

    it 'keeps a newer review pending after its predecessor commits and retries only that newer review' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      tick = scoped_tick.fetch(:tick_number)
      updated = Queue.new
      worker = nil
      result = host.acknowledge_dream!(tick_number: tick) do
        allow(Time).to receive(:now).and_return(start + 10)
        worker = Thread.new { updated << scoped_tick.fetch(:tick_number) }
        expect(updated.pop(timeout: 2)).to eq(tick + 1)
        true
      end
      worker.value
      expect(result).to include(success: true)
      expect(host.idle_clock).to include(last_dream_completed_at: micros, last_dream_deferred_at: micros + 10_000_000)
      expect(host.acknowledge_dream!(tick_number: tick)).to include(success: false)
      expect(host.awaiting_dream?(tick_number: tick + 1)).to be(true)
      expect(host.acknowledge_dream!(tick_number: tick + 1) do |projected|
        expect(projected).to include(last_dream_deferred_at: nil, last_dream_completed_at: micros + 10_000_000)
        true
      end).to include(success: true)
      expect(host.idle_clock).to include(last_dream_deferred_at: nil, last_dream_completed_at: micros + 10_000_000)
    end

    it 'keeps the newer success when two journals finish out of order' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      tick = scoped_tick.fetch(:tick_number)
      finished = Queue.new
      worker = nil
      result = host.acknowledge_dream!(tick_number: tick) do
        allow(Time).to receive(:now).and_return(start + 15)
        worker = Thread.new do
          newer = scoped_tick.fetch(:tick_number)
          finished << host.acknowledge_dream!(tick_number: newer) { true }
        end
        expect(finished.pop(timeout: 2)).to include(success: true)
        true
      end
      worker.value
      expect(result).to include(success: true)
      expect(host.idle_clock).to include(last_dream_deferred_at: nil, last_dream_completed_at: micros + 15_000_000)
    end

    it 'refuses a recursive mode change during a journal commit and releases the reservation on failure' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      tick = scoped_tick.fetch(:tick_number)
      expect do
        host.acknowledge_dream!(tick_number: tick) { host.set_mode(mode: :full_active) }
      end.to raise_error(ThreadError, /journal commit/)
      expect(host.idle_clock).to include(last_dream_completed_at: nil, last_dream_deferred_at: micros)
      expect(host.execute_tick).to include(tick_number: tick + 1)
    end

    it 'keeps an unconfirmed narration deferred after restart or a subsequent tick' do
      host.execute_tick(signals: [{ source_type: :human_direct }])
      result = scoped_tick
      expect(client.restore_idle_clock(clock: host.idle_clock)).to eq(success: true)
      host.execute_tick
      [host, client].each do |receiver|
        expect(receiver.acknowledge_dream!(tick_number: result.fetch(:tick_number))).to include(success: false)
        expect(receiver.idle_clock).to include(last_dream_completed_at: nil, last_dream_deferred_at: micros)
      end
    end

    it 'requires a successful personal narration on an idle tick' do
      cases = [
        { phase_handlers: {} },
        { phase_handlers: { dream_narration: ->(**) { { status: :completed, success: false } } } },
        { phase_handlers: { dream_narration: ->(**) { { status: :skipped, success: true } } } },
        { phase_handlers: { dream_narration: ->(**) { { status: :completed, success: true, meaningful: false } } } },
        { dream: { identity: 'other', scope: 'opaque' } },
        { dream: { identity: 'reader' } },
        { dream: { identity: 'reader', scope: ' ' } },
        { signals: [{ source_type: :ambient, salience: 0.1 }] }
      ]
      cases.each do |options|
        number = scoped_tick(**options).fetch(:tick_number)
        expect(host.acknowledge_dream!(tick_number: number)).to eq(success: false, reason: :stale_dream)
        expect(host.tick_status).to include(last_dream_completed_at: nil, last_dream_deferred_at: start)
      end
    end
  end

  it 'round-trips only a stable mode and exact microseconds into a new host without replaying the tick' do
    client.execute_tick(signals: [{ source_type: :human_direct, content: 'private message' }], identity: 'person',
                        phase_handlers: { action_selection: ->(**) { { decision: 'private result' } } })
    expect(client.idle_clock).to eq(clock)
    wire = Legion::JSON.dump(client.idle_clock)
    expect(wire).not_to include('person', 'private', 'history', 'tick_count')
    expect(host.restore_idle_clock(clock: Legion::JSON.load(wire), trace: 'ignored')).to eq(success: true)
    expect(host.tick_status).to include(mode: :full_active, tick_count: 0, phases_completed: [], current_phase: nil, last_signal_at: start)
    expect(host.idle_clock).to eq(clock)
    expect(host.idle_transition).to include(due: false, mode: :full_active)
    allow(Time).to receive(:now).and_return(start + 300)
    expect(host.idle_transition).to include(due: true, mode: :sentinel)
    expect(host.execute_tick).to include(tick_number: 1, mode: :sentinel)
    expect(client.tick_status).to include(tick_count: 1, mode: :full_active)
  end

  it 'keeps an ambient-only clock and evaluates the active settings after restart' do
    client.execute_tick(signals: [{ source_type: :sensor, salience: 0.1 }])
    expect(client.idle_clock).to eq(clock.merge(mode: 'sentinel', last_high_salience_at: nil))
    expect(host.restore_idle_clock(clock: client.idle_clock)).to eq(success: true)
    allow(Time).to receive(:now).and_return(start + 60)
    expect(host.idle_transition).to include(due: false, mode: :sentinel)
    Legion::Settings.with_overlay(extensions: { tick: { sentinel_to_dream_threshold: 60 } }) do
      expect(host.idle_transition).to include(due: true, mode: :dormant_active)
    end
    expect(host.idle_transition).to include(due: false, mode: :sentinel)
  end

  it 'projects the restored dream boundary repeatedly without advancing the host' do
    policy = { active_timeout: 1, sentinel_to_dream_threshold: 2.5 }
    Legion::Settings.with_overlay(extensions: { tick: policy }) do
      timing = Legion::Settings[:extensions][:tick]
      clock.freeze
      deadline = Legion::Extensions::Tick::Helpers::Timing.next_dream_at(clock: clock, timing: timing)
      expect(deadline).to eq(start + 2.5)
      expect(host.restore_idle_clock(clock: clock)).to eq(success: true)
      allow(Time).to receive(:now).and_return(start + 1)
      expect(host.execute_tick).to include(mode: :sentinel)
      before = host.tick_status
      allow(Time).to receive(:now).and_return(deadline - 0.000001)
      expect(host.idle_transition).to include(due: false)
      expect(Legion::Extensions::Tick::Helpers::Timing.next_dream_at(clock: host.idle_clock, timing: timing)).to eq(deadline)
      allow(Time).to receive(:now).and_return(deadline)
      expect(host.idle_transition).to include(due: true, mode: :dormant_active)
      expect(host.tick_status).to eq(before)
    end
  end

  it 'preserves completed and deferred backoff without exporting an override or an in-flight dream' do
    client.execute_tick(signals: [{ source_type: :human_direct }])
    client.set_mode(mode: :dormant_active)
    expect(client.idle_clock).to be_nil
    during = []
    handlers = Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.to_h do |phase|
      [phase, lambda { |**|
        during << client.idle_clock
        { status: :completed }
      }]
    end
    allow(Time).to receive(:now).and_return(start + 20)
    client.execute_tick(phase_handlers: handlers)
    expect(during).to all(be_nil)
    expect(client.idle_clock[:last_dream_completed_at]).to eq(micros + 20_000_000)
    allow(Time).to receive(:now).and_return(start + 40)
    client.set_mode(mode: :dormant_active)
    client.execute_tick
    expect(client.idle_clock).to include(mode: 'dormant', last_dream_completed_at: micros + 20_000_000, last_dream_deferred_at: micros + 40_000_000)
    expect(host.restore_idle_clock(clock: Legion::JSON.load(Legion::JSON.dump(client.idle_clock)))).to eq(success: true)
    allow(Time).to receive(:now).and_return(start + 1819)
    expect(host.idle_transition).to include(due: false, mode: :dormant)
    allow(Time).to receive(:now).and_return(start + 1820)
    expect(host.idle_transition).to include(due: true, mode: :dormant_active)
  end

  it 'retries an already idle review after a five-field clock restore without another signal' do
    client.execute_tick(signals: [{ source_type: :human_direct }])
    allow(Time).to receive(:now).and_return(start + 300)
    expect(client.execute_tick).to include(mode: :sentinel)
    allow(Time).to receive(:now).and_return(start + 600)
    expect(client.execute_tick).to include(scheduled_mode: :dormant_active, mode: :dormant)
    saved = clock.merge(mode: 'dormant', last_dream_deferred_at: micros + 600_000_000)
    expect(client.idle_clock).to eq(saved)
    expect(host.restore_idle_clock(clock: saved)).to eq(success: true)
    allow(Time).to receive(:now).and_return(start + 899)
    expect(host.idle_transition).to include(due: false)
    Legion::Settings.with_overlay(extensions: { tick: { dream_retry_interval: 299 } }) do
      expect(host.idle_transition).to include(due: true, mode: :dormant_active)
    end
    expect(host.idle_transition).to include(due: false)
    allow(Time).to receive(:now).and_return(start + 900)
    expect(host.execute_tick).to include(scheduled_mode: :dormant_active)
  end

  it 'supersedes stale retries when a real signal arrives while preserving completion backoff' do
    saved = clock.merge(mode: 'dormant', last_dream_deferred_at: micros)
    expect(host.restore_idle_clock(clock: saved)).to eq(success: true)
    allow(Time).to receive(:now).and_return(start + 10)
    expect(host.execute_tick(signals: [{ source_type: :ambient }])).to include(mode: :sentinel)
    Legion::Settings.with_overlay(extensions: { tick: { dream_retry_interval: 3600 } }) do
      allow(Time).to receive(:now).and_return(start + 609)
      expect(host.idle_transition).to include(due: false)
      allow(Time).to receive(:now).and_return(start + 610)
      expect(host.idle_transition).to include(due: true, mode: :dormant_active)
    end
  end

  it 'does not revive the replaced retry after same-microsecond input and restart' do
    expect(client.restore_idle_clock(clock: clock.merge(mode: 'dormant', last_dream_deferred_at: micros))).to eq(success: true)
    allow(Time).to receive(:now).and_return(start + Rational(1, 10_000_000))
    client.execute_tick(signals: [{ source_type: :human_direct }])
    expect(host.restore_idle_clock(clock: client.idle_clock)).to eq(success: true)
    timing = Legion::Extensions::Tick.default_settings.merge(dream_retry_interval: 3600)
    expect(Legion::Extensions::Tick::Helpers::Timing.next_dream_at(clock: host.idle_clock, timing: timing)).to eq(start + 600)
  end

  it 'rejects malformed or impossible clocks without partially updating the host' do
    invalid = [nil, [], {}, clock.except(:last_dream_completed_at), clock.merge(history: []), clock.merge('mode' => 'dormant'),
               clock.merge(mode: :sentinel), clock.merge(mode: 'dormant_active'), clock.merge(mode: 'unknown'), clock.merge(last_signal_at: nil),
               clock.merge(last_signal_at: micros - 1)]
    %i[last_signal_at last_high_salience_at last_dream_completed_at last_dream_deferred_at].each do |field|
      [false, -1, micros + 1, 1.5, Float::NAN, Float::INFINITY, start, '123', {}].each { |value| invalid << clock.merge(field => value) }
    end
    baseline = host.tick_status
    invalid.each do |item|
      expect(host.restore_idle_clock(clock: item)).to eq(success: false, reason: :invalid_clock)
      expect(host.tick_status).to eq(baseline)
    end
    expect(host.restore_idle_clock(clock: clock)).to eq(success: true)
    expect(host.restore_idle_clock(clock: clock.merge(mode: 'sentinel'))).to eq(success: false, reason: :already_active)
    expect(host.idle_clock).to eq(clock)
  end

  it 'does not overwrite an active, explicitly initialized or forced client' do
    client.execute_tick
    host.set_mode(mode: :dormant)
    [client, host, Legion::Extensions::Tick::Client.new(mode: :sentinel)].each do |target|
      baseline = target.tick_status
      expect(target.restore_idle_clock(clock: clock)).to eq(success: false, reason: :already_active)
      expect(target.tick_status).to eq(baseline)
    end
    expect(host.idle_transition).to include(due: true, mode: :dormant)
  end
end
