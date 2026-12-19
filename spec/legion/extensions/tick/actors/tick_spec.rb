# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/tick/actors/tick'
require 'legion/extensions/tick/runners/tick'

RSpec.describe Legion::Extensions::Tick::Actor::Tick do
  include_context 'a hosted Tick timer'

  subject(:actor) { described_class.new }

  let(:runner) { Legion::Extensions::Tick::Runners::Tick }

  it 'uses Every and Runner for the only timer, without creating a task for each heartbeat' do
    expect(actor).to be_enabled
    expect(actor.runner_class).to eq(runner)
    expect(actor.function).to eq(:heartbeat)
    expect(actor.time).to eq(1)
    expect(actor).to be_run_now
    expect(actor).to be_use_runner
    expect(actor).not_to be_generate_task
    expect(actor).not_to be_check_subtask
    expect(actor).not_to be_remote_invocable
    expect(timers).to contain_exactly(hash_including(interval: 1, run_now: true))
    expect(timers.first[:timer]).to have_received(:execute).once
    expect(Legion::Runner).to receive(:run)
      .with(hash_including(runner_class: runner, function: :heartbeat, generate_task: false, check_subtask: false))
      .and_call_original
    expect(Legion::Extensions::Tick::Runners::Orchestrator).to receive(:execute_tick)
      .with(signals: [], phase_handlers: {}).once.and_call_original
    timers.first[:callback].call
  end

  it 'builds just the heartbeat timer and no work subscription' do
    extension = Legion::Extensions::Tick
    allow(extension).to receive(:build_transport)
    extension.autobuild
    expect(extension.actors.keys).to eq([:tick])
    expect(extension.actors[:tick]).to include(type: 'literal', actor_class: described_class)
    expect(extension.runners.keys).to contain_exactly(:orchestrator, :tick)
    expect(extension.runners[:tick][:class_methods].keys).to eq([:heartbeat])
    expect(extension.routes.keys.grep(%r{/tick/heartbeat})).to be_empty
    expect(runner.definition_for(:heartbeat)).to include(remote_invocable: false, mcp_exposed: false)
  end

  it 'uses standalone settings when only the GAIA settings namespace is loaded' do
    stub_const('Legion::Gaia', Module.new)
    timer_settings[:heartbeat_interval] = 2.75
    expect(actor.time).to eq(2.75)
  end

  it 'does not create a timer when Cortex owns scheduling' do
    stub_const('Legion::Extensions::Cortex', Module.new)
    expect(actor).not_to be_enabled
    expect(timers).to be_empty
  end

  it 'does not create a timer for a disabled extension' do
    timer_settings[:enabled] = false
    expect(actor).not_to be_enabled
    expect(timers).to be_empty
  end

  context 'with a GAIA host' do
    let(:job) { { tick: 7, started_at: '2026-12-18T18:00:00.123456789Z', prepare_only: false } }
    let(:goals) { stub_const('Legion::Extensions::Agentic::Executive::Runners::Goals', Module.new) }

    before do
      stub_const('Legion::Gaia', Module.new)
      allow(Legion::Gaia).to receive_messages(started?: true, router_mode?: false, settings: { heartbeat_interval: 0.125 })
      allow(Legion::Gaia).to receive(:heartbeat).with(no_args).and_return({ mode: :sentinel })
    end

    it 'uses the agent interval and keeps normal ticks free of Executive tasks' do
      expect(actor.time).to eq(0.125)
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(Legion::Gaia).to receive(:heartbeat).with(no_args).once
      timers.first[:callback].call
    end

    it 'queues only the idle tick arguments and lets Ingress create the task' do
      queue = []
      target = goals
      allow(Legion::Gaia).to receive(:heartbeat) do |&idle|
        idle.call(**job)
        { mode: :dormant, identity: 'reader', results: { content: 'not task data' } }
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).to receive(:run).with(
        runner_class: target, function: 'advance', source: 'lex-tick', payload: { args: job },
        generate_task: true, check_subtask: true
      ).once.and_return(status: 'task.completed')
      expect(actor.runner[:result]).to eq(success: true, status: :queued)
      expect(queue.size).to eq(1)
      queue.first.call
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

    it 'does not hide the original heartbeat exception' do
      error = NoMethodError.new('missing callback')
      allow(Legion::Gaia).to receive(:heartbeat).and_raise(error)
      expect { runner.heartbeat }.to raise_error(error)
    end
  end

  it 'uses a positive settings default for invalid standalone intervals' do
    [0, -3, nil, 'bad', Float::NAN, Float::INFINITY].each do |value|
      timer_settings[:heartbeat_interval] = value
      expect(described_class.new.time).to eq(Legion::Extensions::Tick.default_settings[:heartbeat_interval])
    end
    expect(timers.map { |entry| entry[:interval] }).to all(eq(1))
  end

  it 'uses the Every delay hook for positive initial jitter without sleeping during boot' do
    allow(Legion::Extensions::Tick::Helpers::Jitter).to receive(:deterministic_jitter)
      .with(task_name: described_class.name, interval_seconds: 60).and_return(5)
    timer_settings[:heartbeat_interval] = 60
    expect(Concurrent::ScheduledTask).to receive(:execute).with(5.0).once.and_yield
    expect(actor).to be_enabled
    expect(timers.first[:timer]).to have_received(:execute).once
  end

  it 'starts immediately when the jitter offset is zero' do
    expect(Concurrent::ScheduledTask).not_to receive(:execute)
    expect(actor.delay).to eq(0)
    expect(timers.first[:timer]).to have_received(:execute).once
  end

  it 'skips jitter entirely when the operator disables it' do
    timer_settings[:jitter_enabled] = false
    timer_settings[:heartbeat_interval] = 60
    expect(Legion::Extensions::Tick::Helpers::Jitter).not_to receive(:deterministic_jitter)
    expect(actor.delay).to eq(0)
    expect(timers.first[:timer]).to have_received(:execute).once
  end

  it 'uses host cancellation for the heartbeat' do
    actor.cancel
    expect(actor).not_to be_enabled
    expect(timers.first[:timer]).to have_received(:shutdown).once
    expect(Legion::Extensions::Tick::Runners::Orchestrator).not_to receive(:execute_tick)
    timers.first[:callback].call
  end
end
