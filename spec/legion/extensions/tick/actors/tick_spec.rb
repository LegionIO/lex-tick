# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/tick/actors/tick'
require 'legion/extensions/tick/runners/tick'

RSpec.describe Legion::Extensions::Tick::Actor::Tick do
  include_context 'a hosted Tick timer'

  subject(:actor) { described_class.new }

  let(:runner) { Legion::Extensions::Tick::Runners::Tick }

  it 'asks Every to run the heartbeat immediately with normal runner dispatch' do
    expect(described_class.superclass).to eq(Legion::Extensions::Actors::Every)
    expect(described_class.options).to eq(run_now: true, check_subtask: false, remote_invocable: false)
    expect(actor).to be_enabled
    expect(actor.function).to eq(:heartbeat)
    expect(actor.schedule).to eq(interval: 1, delay: 0)
    expect { |fire| actor.runner(&fire) }.to yield_with_args(:heartbeat)
    expect(Legion::Extensions::Tick::Runners::Orchestrator).to receive(:execute_tick)
      .with(signals: [], phase_handlers: {}).once.and_call_original
    expect(runner.heartbeat).to eq(success: true, status: :standalone)
  end

  it 'declares one matching local heartbeat without remote subscriptions, HTTP routes or model tools' do
    expect(Dir['lib/legion/extensions/tick/actors/*.rb'].map { |path| File.basename(path) }).to eq(['tick.rb'])
    expect(described_class.name.sub('::Actor::', '::Runners::')).to eq(runner.name)
    expect(Legion::Extensions::Tick.remote_invocable?).to be(false)
    expect(runner.public_instance_methods(false)).to contain_exactly(:heartbeat)
    expect(runner.methods(false)).to be_empty
    expect(runner.skip_routes).to eq([:heartbeat])
    expect(runner.definition_for(:heartbeat)).to include(remote_invocable: false, mcp_exposed: false)
  end

  it 'uses the standalone runner when only the GAIA settings namespace is loaded' do
    stub_const('Legion::Gaia', Module.new)
    expect(runner.heartbeat).to eq(success: true, status: :standalone)
    timer_settings[:heartbeat_interval] = 2.75
    expect(actor.time).to eq(2.75)
  end

  it 'does not create a timer when Cortex owns scheduling' do
    stub_const('Legion::Extensions::Cortex', Module.new)
    expect(actor).not_to be_enabled
    expect(actor.schedule).to be_nil
  end

  it 'does not create a timer for a disabled extension' do
    timer_settings[:enabled] = false
    expect(actor).not_to be_enabled
    expect(actor.schedule).to be_nil
    timer_settings[:enabled] = true
    expect { |fire| actor.runner(&fire) }.not_to yield_control
  end

  it 'skips queued callbacks while disabled and resumes on the same timer when enabled' do
    schedule = actor.schedule
    expect(actor).to be_active
    Legion::Settings.with_overlay({ extensions: { tick: { enabled: false } } }) do
      expect(actor).not_to be_enabled
      expect { |fire| actor.runner(&fire) }.not_to yield_control
    end
    expect(actor.schedule).to equal(schedule)
    expect { |fire| actor.runner(&fire) }.to yield_with_args(:heartbeat)
  end

  it 'requires a boolean true to enable the heartbeat' do
    [nil, 'false', 0].each do |value|
      timer_settings[:enabled] = value
      expect(described_class.new.schedule).to be_nil
    end
  end

  it 'keeps a cancellation effective when the extension is enabled again' do
    expect(actor).to be_active
    timer_settings[:enabled] = false
    actor.cancel
    timer_settings[:enabled] = true
    expect(actor).not_to be_active
    expect { |fire| actor.runner(&fire) }.not_to yield_control
  end

  context 'with a GAIA host' do
    let(:job) { { tick: 7, started_at: '2026-12-18T18:00:00.123456789Z', prepare_only: false } }
    let(:goals) { stub_const('Legion::Extensions::Agentic::Executive::Runners::Goals', Module.new) }

    before do
      stub_const('Legion::Gaia', Module.new)
      allow(Legion::Gaia).to receive_messages(started?: true, router_mode?: false)
      allow(Legion::Gaia).to receive(:heartbeat).with(no_args).and_return({ mode: :sentinel })
    end

    it 'uses Tick cadence with GAIA running and keeps normal ticks free of Executive tasks' do
      timer_settings[:heartbeat_interval] = 0.125
      expect(Legion::Gaia).not_to receive(:settings)
      expect(actor.time).to eq(0.125)
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(Legion::Gaia).to receive(:heartbeat).with(no_args).once
      expect(runner.heartbeat).to eq(success: true, status: :ticked)
    end

    it 'queues only the idle tick arguments and lets Ingress create the task' do
      queue = []
      target = goals
      allow(Legion::Gaia).to receive(:heartbeat) do |&idle|
        idle.call(**job, identity: 'reader', context: { trace: 'private' })
        { mode: :dormant, identity: 'reader', results: { content: 'not task data' } }
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      allow(Legion::Ingress).to receive(:run).and_return(status: 'task.completed')

      expect(runner.heartbeat).to eq(success: true, status: :queued)
      expect(queue.size).to eq(1)
      expect(Legion::Ingress).not_to have_received(:run)
      queue.first.call
      expect(Legion::Ingress).to have_received(:run).with(
        runner_class: target, function: 'advance', source: 'lex-tick', payload: { args: job },
        generate_task: true, check_subtask: true
      ).once
    end

    it 'preserves preparation-only requests and lets the original worker exception propagate' do
      goals
      queue = []
      audit = job.merge(prepare_only: true)
      allow(Legion::Gaia).to receive(:heartbeat) do |&idle|
        idle.call(**audit)
        { mode: :dormant_active }
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      failure = IOError.new('worker failure')
      expect(Legion::Ingress).to receive(:run).with(hash_including(payload: { args: audit })).and_raise(failure)

      expect(runner.heartbeat).to eq(success: true, status: :queued)
      expect { queue.fetch(0).call }.to raise_error(failure)
    end

    it 'reports a refused handoff and never executes it inline' do
      goals
      allow(Legion::Gaia).to receive(:heartbeat) { |&idle|
        idle.call(**job)
        {}
      }
      allow(Legion::Dispatch).to receive(:submit).and_return(false)
      expect(Legion::Ingress).not_to receive(:run)
      expect(runner.heartbeat).to eq(success: false, status: :rejected)
    end

    it 'does not submit when the host has no Executive runner' do
      hide_const('Legion::Extensions::Agentic::Executive::Runners::Goals')
      allow(Legion::Gaia).to receive(:heartbeat) do |&idle|
        idle.call(**job)
        {}
      end
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :unavailable)
    end

    it 'uses the standalone orchestrator on a router' do
      allow(Legion::Gaia).to receive(:router_mode?).and_return(true)
      expect(Legion::Gaia).not_to receive(:heartbeat)
      expect(runner.heartbeat).to include(status: :standalone)
    end

    it 'reports a rejected GAIA tick without submitting an Executive job' do
      allow(Legion::Gaia).to receive(:heartbeat).and_return(error: :contained)
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :contained)
    end

    it 'reports a stale dream without credit, private context or a follow-up job' do
      allow(Legion::Gaia).to receive(:heartbeat).and_return(status: :skipped, reason: :stale_dream, identity: 'reader', results: { private: true })
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :stale_dream)
    end

    it 'submits at most one Executive handoff from a heartbeat' do
      goals
      allow(Legion::Gaia).to receive(:heartbeat) do |&idle|
        2.times { idle.call(**job) }
        { mode: :dormant }
      end
      expect(Legion::Dispatch).to receive(:submit).once.and_return(true)
      expect(runner.heartbeat).to eq(success: true, status: :queued)
    end

    it 'does not hide the original heartbeat exception' do
      error = NoMethodError.new('missing callback')
      allow(Legion::Gaia).to receive(:heartbeat).and_raise(error)
      expect { runner.heartbeat }.to raise_error(error)
    end
  end

  it 'rejects invalid intervals before scheduling a timer' do
    [nil, false, 0, -1, -3, 'bad', Float::NAN, Float::INFINITY, -Float::INFINITY, 10**500].each do |value|
      timer_settings[:heartbeat_interval] = value
      expect { described_class.new }.to raise_error(ArgumentError, /heartbeat_interval/)
    end
  end

  it 'validates fractional seconds and explicit jitter at startup' do
    timer_settings.merge!(heartbeat_interval: '2.75', jitter_enabled: true)
    expect(Legion::Extensions::Tick::Helpers::Jitter).to receive(:deterministic_jitter)
      .with(task_name: described_class.name, interval_seconds: 2.75).and_call_original
    expect(actor.schedule).to eq(interval: 2.75, delay: 0)
  end

  it 'rejects a malformed jitter switch instead of guessing whether to delay' do
    [nil, 0, 'invalid', 'false'].each do |value|
      timer_settings[:jitter_enabled] = value
      expect { described_class.new }.to raise_error(ArgumentError, /jitter_enabled/)
    end
  end

  it 'surfaces a failure in the injected settings reader before scheduling' do
    timer = described_class.allocate
    allow(timer).to receive(:settings).and_raise(ArgumentError, 'settings reader')
    expect { timer.send(:initialize) }.to raise_error(ArgumentError, 'settings reader')
    expect(timer.schedule).to be_nil
  end

  it 'uses the Every delay hook for positive initial jitter without sleeping during boot' do
    allow(Legion::Extensions::Tick::Helpers::Jitter).to receive(:deterministic_jitter)
      .with(task_name: described_class.name, interval_seconds: 60).and_return(5)
    timer_settings[:heartbeat_interval] = 60
    expect(actor).to be_enabled
    expect(actor.schedule).to eq(interval: 60, delay: 5)
  end

  it 'uses the configured deterministic offset when Every initializes' do
    timer_settings.merge!(heartbeat_interval: 90, jitter_ratio: 0.4, jitter_cap: 11)
    expected = Digest::SHA256.hexdigest(described_class.name).to_i(16) % 11
    expect(actor.schedule).to eq(interval: 90, delay: expected)
  end

  it 'rejects an invalid jitter setting before starting the host timer' do
    timer_settings[:jitter_cap] = -1
    expect { described_class.new }.to raise_error(ArgumentError, /jitter_cap/)
  end

  it 'starts immediately when the jitter offset is zero' do
    expect(actor.schedule).to eq(interval: 1, delay: 0)
  end

  it 'skips jitter entirely when the operator disables it' do
    timer_settings[:jitter_enabled] = false
    timer_settings[:heartbeat_interval] = 60
    expect(Legion::Extensions::Tick::Helpers::Jitter).not_to receive(:deterministic_jitter)
    expect(actor.schedule).to eq(interval: 60, delay: 0)
  end

  it 'uses host cancellation for the heartbeat' do
    expect(actor).to be_active
    actor.cancel
    expect(actor).not_to be_active
    expect(actor).not_to be_enabled
    expect(actor.schedule).to be_nil
    expect { |fire| actor.runner(&fire) }.not_to yield_control
  end
end
