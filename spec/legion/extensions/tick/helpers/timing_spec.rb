# frozen_string_literal: true

require 'legion/extensions/tick/helpers/timing'
require 'legion/extensions/tick/helpers/state'

RSpec.describe Legion::Extensions::Tick::Helpers::Timing do
  let(:configured) { Legion::Extensions::Tick.default_settings }

  describe '.next_dream_at' do
    let(:start) { Time.utc(2026, 2, 1, 10, 15, 0, 123_456) }
    let(:micros) { (start.to_r * 1_000_000).to_i }
    let(:clock) do
      { mode: 'full_active', last_signal_at: micros, last_high_salience_at: micros, last_dream_completed_at: nil, last_dream_deferred_at: nil }
    end

    def earliest(now: start, **changes)
      described_class.next_dream_at(clock: clock.merge(changes).freeze, timing: configured, now: now)
    end

    it 'uses high salience for active cooldown and any signal for the sentinel window' do
      expect(earliest).to eq(start + 600)
      configured.merge!(active_timeout: 900.25, sentinel_to_dream_threshold: 10)
      expect(earliest).to eq(start + 900.25)
      expect(earliest(last_high_salience_at: micros - 60_000_000)).to eq(start + 840.25)
      expect(earliest(last_high_salience_at: nil)).to eq(start + 900.25)
      expect(earliest(mode: 'sentinel')).to eq(start + 10)
      expect(earliest(mode: 'dormant')).to eq(start + 1800)
    end

    it 'uses the dormant deadline when sentinel expiry wins or its dream window has passed' do
      configured.merge!(sentinel_timeout: 600, sentinel_to_dream_threshold: 600)
      expect(earliest).to eq(start + 1800)
      configured[:sentinel_to_dream_threshold] = 500
      expect(earliest(mode: 'sentinel', now: start + 599)).to eq(start + 500)
      expect(earliest(mode: 'sentinel', now: start + 600)).to eq(start + 1800)
      configured[:dream_idle_threshold] = 100
      expect(earliest(mode: 'sentinel', now: start + 601)).to eq(start + 600)
      configured[:active_timeout] = 700
      expect(earliest).to eq(start + 700)
    end

    it 'waits for both backoffs even if one would still fit inside the sentinel window' do
      configured.merge!(sentinel_timeout: 1000, dream_backoff_interval: 800, dream_retry_interval: 800)
      timestamps = { last_dream_completed_at: micros + 10_000_000, last_dream_deferred_at: micros + 20_000_000 }
      expect(earliest(now: start + 20, **timestamps)).to eq(start + 820)
      timestamps[:last_dream_completed_at] = micros + 200_000_000
      expect(earliest(now: start + 200, **timestamps)).to eq(start + 1800)
      configured[:dream_idle_threshold] = 90
      expect(earliest(now: start + 200, mode: 'dormant', **timestamps)).to eq(start + 1000)
    end

    it 'uses a distinct retry for a deferred review, preserving the completion guard' do
      configured.merge!(dream_retry_interval: 12.5, dream_backoff_interval: 80)
      marked = { mode: 'dormant', last_dream_deferred_at: micros + 5_000_000 }
      expect(earliest(now: start + 5, **marked)).to eq(start + 17.5)
      expect(earliest(now: start + 5, **marked, last_dream_completed_at: micros)).to eq(start + 80)
      expect(earliest(now: start + 7, **marked, last_signal_at: micros + 6_000_000)).to eq(start + 1806)
      expect(earliest(now: start + 7, **marked, last_dream_completed_at: micros + 6_000_000)).to eq(start + 1800)
    end

    it 'identifies the natural transitions still required after a saved deadline' do
      configured.merge!(sentinel_timeout: 12.5, sentinel_to_dream_threshold: 3, dream_retry_interval: 3.5,
                        active_timeout: 3, dream_idle_threshold: 16.5)
      saved = clock.merge(mode: 'sentinel', last_dream_deferred_at: micros + 2_000_000)
      expect(described_class.next_dream_at(clock: saved, timing: configured, now: start + 14)).to eq(start + 12.5)
      expect(described_class.dream_transition_pending?(clock: saved, timing: configured, now: start + 14)).to be(true)
      expect(described_class.dream_transition_pending?(clock: saved, timing: configured, now: start + 6)).to be(false)
      expect(described_class.dream_transition_pending?(clock: clock, timing: configured, now: start + 6)).to be(true)
    end

    it 'omits unavailable schedules and validates live settings' do
      expect(described_class.next_dream_at(clock: nil, timing: configured)).to be_nil
      expect(earliest(last_signal_at: micros + 1)).to be_nil
      expect(earliest(mode: 'dormant_active')).to be_nil
      [false, nil, 'false', 0].each do |value|
        configured[:enabled] = value
        expect(earliest).to be_nil
      end
      configured.merge!(enabled: true, dream_backoff_interval: 0)
      expect { earliest }.to raise_error(ArgumentError, /dream_backoff_interval/)
    end
  end
  describe '.dream_due?' do
    let(:timing) { { dream_idle_threshold: 1800, dream_backoff_interval: 1800, dream_retry_interval: 300 } }
    let(:now) { Time.utc(2026, 2, 1, 10, 25, 1) }

    before { allow(Time).to receive(:now).and_return(now) }

    def dream_due(state:, idle: 601)
      described_class.send(:dream_due?, state: state, timing: timing, idle: idle)
    end

    it 'keeps both backoffs attached to one receipt snapshot across a concurrent commit' do
      before_commit = double(mode: :dormant, last_signal_at: now - 601)
      allow(before_commit).to receive(:last_dream_receipts).and_return([nil, now - 1])
      after_commit = double(mode: :dormant, last_signal_at: now - 601)
      allow(after_commit).to receive(:last_dream_receipts).and_return([now, nil])

      expect(dream_due(state: before_commit)).to be(false)
      expect(dream_due(state: after_commit)).to be(false)
      expect(before_commit).to have_received(:last_dream_receipts).once
      expect(after_commit).to have_received(:last_dream_receipts).once
    end
  end

  it 'validates the original operating windows, salience and mode budgets without changing settings' do
    expect(configured).to include(
      active_timeout: 300, sentinel_timeout: 3600, dream_idle_threshold: 1800, mode_history_limit: 50,
      sentinel_to_dream_threshold: 600, dream_backoff_interval: 1800, dream_retry_interval: 300, high_salience_threshold: 0.7,
      tick_budgets: { dormant: 0.2, dormant_active: 5.0, sentinel: 0.5, full_active: 5.0 }
    )
    expect(described_class.validate!(settings: configured)).to be(true)
    expect(configured).not_to be_frozen
    expect(configured[:tick_budgets]).not_to be_frozen
    expect(configured).to eq(Legion::Extensions::Tick.default_settings)
  end

  it 'requires the native settings hash and all configured keys' do
    [nil, false, []].each do |value|
      expect { described_class.validate!(settings: value) }.to raise_error(ArgumentError, /extensions\.tick/)
    end
    configured.delete(:active_timeout)
    expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /active_timeout/)
  end

  it 'rejects invalid operating windows and non-finite salience thresholds' do
    Legion::Extensions::Tick::Helpers::Timing::WINDOWS.each do |key|
      configured.replace(Legion::Extensions::Tick.default_settings)
      [nil, false, '1', 0, -1, Float::NAN, Float::INFINITY, 10**500].each do |bad|
        configured[key] = bad
        expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /#{key}/)
      end
    end

    [nil, false, -0.1, 1.01, '0.5', Float::NAN, Float::INFINITY].each do |bad|
      configured.replace(Legion::Extensions::Tick.default_settings.merge(high_salience_threshold: bad))
      expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /high_salience_threshold/)
    end
  end

  it 'rejects nonpositive, noninteger and malformed history limits' do
    [nil, false, 0, -1, 2.5, 2.0, '5', Float::NAN, Float::INFINITY].each do |bad|
      configured[:mode_history_limit] = bad
      expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /mode_history_limit/)
    end
  end

  it 'enforces the mode-specific ceilings and rejects invalid or unknown budget entries' do
    limits = Legion::Extensions::Tick.default_settings[:tick_budgets]
    limits.each do |mode, ceiling|
      [nil, true, '0.1', -1, 0, Float::NAN, Float::INFINITY, ceiling + 0.01].each do |bad|
        configured[:tick_budgets] = limits.merge(mode => bad)
        expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /tick_budgets\.#{mode}/)
      end
    end

    [nil, [], 'invalid', { unknown: 0.1 }].each do |bad|
      configured[:tick_budgets] = bad
      expect { described_class.validate!(settings: configured) }.to raise_error(ArgumentError, /tick_budgets/)
    end
  end
end
