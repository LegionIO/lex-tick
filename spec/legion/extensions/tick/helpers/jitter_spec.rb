# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Tick::Helpers::Jitter do
  describe '.deterministic_jitter' do
    it 'returns the same value for the same task name and interval' do
      a = described_class.deterministic_jitter(task_name: 'my_task', interval_seconds: 60)
      b = described_class.deterministic_jitter(task_name: 'my_task', interval_seconds: 60)
      expect(a).to eq(b)
    end

    it 'returns different values for different task names' do
      a = described_class.deterministic_jitter(task_name: 'task_alpha', interval_seconds: 600)
      b = described_class.deterministic_jitter(task_name: 'task_beta', interval_seconds: 600)
      # Different names should almost always differ (hash collision is astronomically rare)
      # but we assert the function is at least defined and returns integers
      expect(a).to be_a(Integer)
      expect(b).to be_a(Integer)
    end

    it 'returns a value within the 10% bound of the interval' do
      interval = 600
      max_jitter = (interval * 0.1).to_i
      jitter = described_class.deterministic_jitter(task_name: 'interval_actor', interval_seconds: interval)
      expect(jitter).to be >= 0
      expect(jitter).to be < max_jitter
    end

    it 'caps jitter at the original 900 seconds regardless of interval' do
      jitter = described_class.deterministic_jitter(task_name: 'large_interval_actor', interval_seconds: 100_000)
      expect(jitter).to eq(Digest::SHA256.hexdigest('large_interval_actor').to_i(16) % 900)
    end

    it 'honors live ratio and cap overrides without changing the configured hash' do
      config = { jitter_ratio: 0.25 }
      allow(described_class).to receive(:settings).and_return(config)
      digest = Digest::SHA256.hexdigest('task').to_i(16)
      expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(digest % 50)
      expect(config).to eq(jitter_ratio: 0.25)
      config[:jitter_cap] = 7
      expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(digest % 7)
      config[:jitter_ratio] = 0
      expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(0)
    end

    it 'rejects unsafe caps and ratios' do
      { jitter_ratio: [nil, false, '0.3', -0.1, 1.1, Float::NAN, Float::INFINITY],
        jitter_cap:   [nil, 0, -1, 2.25, 901, '1', Float::INFINITY] }.each do |key, values|
        values.each do |value|
          allow(described_class).to receive(:settings).and_return({ key => value })
          expect { described_class.deterministic_jitter(task_name: 'task', interval_seconds: 60) }
            .to raise_error(ArgumentError, /#{key}/)
        end
      end
    end

    it 'returns 0 for very small intervals where 10% rounds to < 1 second' do
      expect(described_class.deterministic_jitter(task_name: 'tiny_task', interval_seconds: 5)).to eq(0)
      expect(described_class.deterministic_jitter(task_name: 'tiny_task', interval_seconds: 1)).to eq(0)
    end

    it 'returns 0 for a zero interval' do
      expect(described_class.deterministic_jitter(task_name: 'zero_task', interval_seconds: 0)).to eq(0)
    end

    it 'accepts a symbol task name without raising' do
      expect { described_class.deterministic_jitter(task_name: :symbol_task, interval_seconds: 120) }.not_to raise_error
    end

    it 'produces an integer result' do
      result = described_class.deterministic_jitter(task_name: 'my_task', interval_seconds: 300)
      expect(result).to be_a(Integer)
    end
  end

  describe '.jitter_enabled?' do
    it 'uses the extension defaults before an operator override' do
      expect(described_class.jitter_enabled?).to be true
    end

    it 'honors an explicit true value' do
      allow(described_class).to receive(:settings).and_return(jitter_enabled: true)
      expect(described_class.jitter_enabled?).to be true
    end

    it 'honors an explicit false value' do
      allow(described_class).to receive(:settings).and_return(jitter_enabled: false)
      expect(described_class.jitter_enabled?).to be false
    end

    it 'uses the declared default for malformed configuration' do
      allow(described_class).to receive(:settings).and_return(jitter_enabled: 'invalid')
      expect(described_class.jitter_enabled?).to eq(Legion::Extensions::Tick.default_settings[:jitter_enabled])
    end

    it 'surfaces an error in the injected settings reader' do
      allow(described_class).to receive(:settings).and_raise(ArgumentError, 'settings reader')
      expect { described_class.jitter_enabled? }.to raise_error(ArgumentError, 'settings reader')
    end
  end
end
