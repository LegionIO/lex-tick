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

  it 'keeps recovery off the shared runner, job and route surfaces' do
    expect(described_class.public_instance_methods(false)).not_to include(:idle_clock, :restore_idle_clock)
    expect(described_class.instance_methods(false)).not_to include(:idle_clock, :restore_idle_clock)
    expect(described_class.methods(false)).not_to include(:idle_clock, :restore_idle_clock)
    expect(described_class.idle_clock).to be_nil
    expect(described_class.restore_idle_clock(clock: clock)).to include(success: false)
    expect(client.idle_clock).to be_nil
    client.execute_tick
    expect(client.idle_clock).to be_nil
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
    allow(Time).to receive(:now).and_return(start + 1820)
    expect(host.idle_transition).to include(due: false, mode: :dormant)
    allow(Time).to receive(:now).and_return(start + 1840)
    expect(host.idle_transition).to include(due: true, mode: :dormant_active)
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
