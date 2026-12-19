# frozen_string_literal: true

require 'legion/extensions/tick/helpers/timing'

RSpec.describe Legion::Extensions::Tick::Helpers::Timing do
  let(:configured) { {} }

  around do |example|
    previous = Legion::Settings[:extensions][:tick]
    Legion::Settings[:extensions][:tick] = configured
    example.run
  ensure
    Legion::Settings[:extensions][:tick] = previous
  end

  it 'supplies the original operating windows, salience and mode budgets before host discovery' do
    expect(described_class.current).to include(
      active_timeout: 300, sentinel_timeout: 3600, dream_idle_threshold: 1800, mode_history_limit: 50,
      sentinel_to_dream_threshold: 600, dream_backoff_interval: 1800, high_salience_threshold: 0.7,
      tick_budgets: { dormant: 0.2, dormant_active: 5.0, sentinel: 0.5, full_active: 5.0 }
    )
    expect(configured).to be_empty
  end

  it 'takes a fresh snapshot of partial overrides without changing or freezing operator settings' do
    configured.merge!(active_timeout: 0.25, tick_budgets: { sentinel: 0.1 })
    first = described_class.current
    expect(first).to be_frozen
    expect(first[:tick_budgets]).to be_frozen
    expect(first[:active_timeout]).to eq(0.25)
    expect(first[:tick_budgets]).to eq(dormant: 0.2, dormant_active: 5.0, sentinel: 0.1, full_active: 5.0)
    expect(configured).to eq(active_timeout: 0.25, tick_budgets: { sentinel: 0.1 })
    configured[:tick_budgets][:sentinel] = 0.4
    expect(first[:tick_budgets][:sentinel]).to eq(0.1)
    expect(described_class.current[:tick_budgets][:sentinel]).to eq(0.4)
    expect(Legion::Extensions::Tick::Helpers::Constants.tick_budget(mode: :sentinel)).to eq(0.4)
  end

  it 'rejects invalid operating windows and non-finite salience thresholds' do
    Legion::Extensions::Tick::Helpers::Timing::WINDOWS.each do |key|
      [nil, false, '1', 0, -1, Float::NAN, Float::INFINITY, 10**500].each do |bad|
        configured.replace(key => bad)
        expect { described_class.current }.to raise_error(ArgumentError, /#{key}/)
      end
    end

    [nil, false, -0.1, 1.01, '0.5', Float::NAN, Float::INFINITY].each do |bad|
      configured.replace(high_salience_threshold: bad)
      expect { described_class.current }.to raise_error(ArgumentError, /high_salience_threshold/)
    end
  end

  it 'rejects nonpositive, noninteger and malformed history limits' do
    [nil, false, 0, -1, 2.5, 2.0, '5', Float::NAN, Float::INFINITY].each do |bad|
      configured.replace(mode_history_limit: bad)
      expect { described_class.current }.to raise_error(ArgumentError, /mode_history_limit/)
    end
  end

  it 'enforces the mode-specific ceilings and rejects invalid or unknown budget entries' do
    limits = Legion::Extensions::Tick.default_settings[:tick_budgets]
    limits.each do |mode, ceiling|
      [nil, true, '0.1', -1, 0, Float::NAN, Float::INFINITY, ceiling + 0.01].each do |bad|
        configured.replace(tick_budgets: { mode => bad })
        expect { described_class.current }.to raise_error(ArgumentError, /tick_budgets\.#{mode}/)
      end
    end

    [nil, [], 'invalid', { unknown: 0.1 }].each do |bad|
      configured.replace(tick_budgets: bad)
      expect { described_class.current }.to raise_error(ArgumentError, /tick_budgets/)
    end
  end
end
