# frozen_string_literal: true

require 'open3'
require 'legion/extensions/tick/client'

RSpec.describe Legion::Extensions::Tick::Client do
  it 'responds to orchestrator methods' do
    client = described_class.new
    expect(client).to respond_to(:execute_tick)
    expect(client).to respond_to(:evaluate_mode_transition)
    expect(client).to respond_to(:tick_status)
    expect(client).to respond_to(:set_mode)
  end

  it 'accepts initial mode' do
    client = described_class.new(mode: :sentinel)
    expect(client.tick_status[:mode]).to eq(:sentinel)
  end

  it 'runs a full active tick with all 16 phases' do
    client = described_class.new(mode: :full_active)
    result = client.execute_tick(signals: [{ salience: 0.9, source_type: :human_direct }])
    expect(result[:phases_executed].size).to eq(16)
  end

  it 'loads partial settings once, keeps sibling defaults and follows reloads on the same client' do
    script = <<~RUBY
      require 'tempfile'
      require 'legion/settings'
      Tempfile.create(['tick', '.json']) do |file|
        File.write(file.path, Legion::JSON.dump({ extensions: { tick: {
          jitter_enabled: false, high_salience_threshold: 0.95, tick_budgets: { sentinel: 0.1 }
        } } }))
        Legion::Settings.load(config_file: file.path)
        Legion::Settings.get.load_module_settings(extensions: { sibling: { enabled: true } })
        require 'legion/extensions/tick/client'
        client = Legion::Extensions::Tick::Client.new
        state = Legion::Extensions::Tick::Helpers::State.new
        before = state.settings
        abort 'lost an explicit false' unless before[:jitter_enabled] == false
        abort 'incomplete budgets' unless before[:tick_budgets] == { dormant: 0.2, dormant_active: 5.0, sentinel: 0.1, full_active: 5.0 }
        abort 'wrong initial threshold' unless client.execute_tick(signals: [{ salience: 0.9 }])[:mode] == :sentinel
        File.write(file.path, Legion::JSON.dump({ extensions: { tick: { high_salience_threshold: 0, tick_budgets: { sentinel: 0.4 } } } }))
        Legion::Settings.reload!
        abort 'lost sibling' unless Legion::Settings[:extensions][:sibling][:enabled]
        abort 'lost defaults' unless state.settings[:jitter_enabled] && state.settings[:active_timeout] == 300
        abort 'missed partial reload' unless state.settings[:tick_budgets][:sentinel] == 0.4
        abort 'mutated the original settings' unless before[:tick_budgets][:sentinel] == 0.1
        abort 'lost explicit zero' unless client.execute_tick(signals: [{ salience: 0 }])[:mode] == :full_active
      end
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', script)
    expect(status.success?).to be(true), output
  end

  it 'isolates parallel clients using different native settings overlays' do
    jobs = [0.2, 0.95].map do |threshold|
      Thread.new do
        Legion::Settings.with_overlay({ extensions: { tick: { high_salience_threshold: threshold } } }) do
          described_class.new.execute_tick(signals: [{ salience: 0.5 }])[:mode]
        end
      end
    end
    expect(jobs.map(&:value)).to eq(%i[full_active sentinel])
    expect(described_class.new.execute_tick(signals: [{ salience: 0.5 }])[:mode]).to eq(:sentinel)
  end

  it 'rejects invalid initial modes before looking up a budget' do
    expect { described_class.new(mode: :unknown) }.to raise_error(ArgumentError, /tick mode/)
  end

  it 'executes standalone without the framework or its test helper supplying logging' do
    script = <<~RUBY
      require 'legion/extensions/tick/client'
      result = Legion::Extensions::Tick::Client.new.execute_tick(
        phase_handlers: { memory_consolidation: ->(**) { { consolidated: true } } }
      )
      abort 'consolidation did not execute' unless result.dig(:results, :memory_consolidation, :consolidated)
      puts 'standalone consolidation completed'
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', script)

    expect(status.success?).to be(true), output
    expect(output).to include('standalone consolidation completed')
  end

  it 'loads logging and executes without framework boot or test helper injection' do
    script = <<~RUBY
      require 'legion/extensions/tick/client'
      result = Legion::Extensions::Tick::Client.new.execute_tick(signals: [{source_type: :human_direct}])
      abort unless result[:mode] == :full_active
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', script)
    expect(status.success?).to be(true), output
  end
end
