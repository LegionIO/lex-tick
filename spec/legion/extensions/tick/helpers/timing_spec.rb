# frozen_string_literal: true

require 'legion/extensions/tick/helpers/timing'

RSpec.describe Legion::Extensions::Tick::Helpers::Timing do
  let(:configured) { Legion::Extensions::Tick.default_settings }

  it 'validates the original operating windows, salience and mode budgets without changing settings' do
    expect(configured).to include(
      active_timeout: 300, sentinel_timeout: 3600, dream_idle_threshold: 1800, mode_history_limit: 50,
      sentinel_to_dream_threshold: 600, dream_backoff_interval: 1800, high_salience_threshold: 0.7,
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
