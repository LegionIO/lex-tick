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
      expect(a).to eq(Digest::SHA256.hexdigest('task_alpha').to_i(16) % 60)
      expect(b).to eq(Digest::SHA256.hexdigest('task_beta').to_i(16) % 60)
      expect(a).not_to eq(b)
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
      digest = Digest::SHA256.hexdigest('task').to_i(16)
      configured = { jitter_ratio: 0.25 }
      Legion::Settings.with_overlay({ extensions: { tick: configured } }) do
        expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(digest % 50)
        Legion::Settings.with_overlay({ extensions: { tick: { jitter_cap: 7 } } }) do
          expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(digest % 7)
        end
        Legion::Settings.with_overlay({ extensions: { tick: { jitter_ratio: 0 } } }) do
          expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(0)
        end
      end
      expect(configured).to eq(jitter_ratio: 0.25)
      expect(described_class.deterministic_jitter(task_name: 'task', interval_seconds: 200)).to eq(digest % 20)
    end

    it 'rejects unsafe caps and ratios' do
      { jitter_ratio: [nil, false, '0.3', -0.1, 1.1, Float::NAN, Float::INFINITY],
        jitter_cap:   [nil, 0, -1, 2.25, 901, '1', Float::INFINITY] }.each do |key, values|
        values.each do |value|
          Legion::Settings.with_overlay({ extensions: { tick: { key => value } } }) do
            expect { described_class.deterministic_jitter(task_name: 'task', interval_seconds: 60) }
              .to raise_error(ArgumentError, /#{key}/)
          end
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
end
