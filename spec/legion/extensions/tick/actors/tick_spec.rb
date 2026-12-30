# frozen_string_literal: true

require 'spec_helper'
require 'open3'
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

  it 'keeps the unbound standalone heartbeat when no shutdown was requested' do
    expect(Legion::Settings[:client]).not_to have_key(:shutting_down)
    expect(actor.runner { runner.heartbeat }).to eq(success: true, status: :standalone)
  end

  it 'does not enter Runner during shutdown and resumes after reload unless cancelled' do
    schedule = actor.schedule
    Legion::Settings.with_overlay({ client: { shutting_down: true } }) do
      expect { |fire| actor.runner(&fire) }.not_to yield_control
    end
    Legion::Settings.with_overlay({ client: { shutting_down: false } }) do
      expect(actor.schedule).to equal(schedule)
      expect { |fire| actor.runner(&fire) }.to yield_with_args(:heartbeat)
    end
    Legion::Settings.with_overlay({ client: { shutting_down: true } }) { actor.cancel }
    expect { |fire| actor.runner(&fire) }.not_to yield_control
  end

  it 'does not create a timer when Cortex owns scheduling' do
    stub_const('Legion::Extensions::Cortex', Module.new)
    expect(actor).not_to be_enabled
    expect(actor.schedule).to be_nil
  end

  it 'drains a pre-binding agent without lending it a dispatcher or reviving a detached host' do
    script = <<~RUBY
      require 'legion/extensions/tick/helpers/heartbeat'
      endpoint = Legion::Extensions::Tick::Helpers::Heartbeat
      abort 'missing standalone' if endpoint.operation
      module Legion::Gaia
        VERSION = '0.10.0'
        def self.heartbeat(**) = block_given? ? :unsafe : :ticked
        def self.started? = true
        def self.router_mode? = true
      end
      host = Legion::Gaia
      abort 'router ran' if endpoint.operation
      host.define_singleton_method(:router_mode?) { false }
      abort 'legacy scheduling' unless endpoint.operation.call { raise 'unexpected job' } == :ticked
      host.define_singleton_method(:bind_goal_operations) {}
      abort 'unbound modern agent' if endpoint.operation
      host.singleton_class.remove_method(:bind_goal_operations)
      endpoint.bind!(operation: -> { :registered })
      abort 'registration ignored' unless endpoint.operation.call == :registered
      endpoint.bind!(operation: nil)
      abort 'legacy fallback after revoke' if endpoint.operation
      endpoint.bind!(operation: -> { :reloaded })
      abort 'reload ignored' unless endpoint.operation.call == :reloaded
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', script)
    expect(status.success?).to be(true), output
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
    let(:job) { { operation_id: 'e' * 64, tick: 7, started_at: '2026-12-18T18:00:00.123456789Z', prepare_only: false } }
    let(:goals) { stub_const('Legion::Extensions::Agentic::Executive::Runners::Goals', Module.new) }

    let(:binding_helper) { Legion::Extensions::Tick::Helpers::Heartbeat }
    let(:host) { double('bound heartbeat') }

    around do |example|
      previous = binding_helper.operation
      binding_helper.bind!(operation: ->(&submit) { host.heartbeat(&submit) })
      example.run
    ensure
      binding_helper.bind!(operation: previous)
    end

    before do
      allow(host).to receive(:heartbeat).with(no_args).and_return({ mode: :sentinel })
    end

    it 'uses Tick cadence with GAIA running and keeps normal ticks free of Executive tasks' do
      timer_settings[:heartbeat_interval] = 0.125
      expect(host).not_to receive(:settings)
      expect(actor.time).to eq(0.125)
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(host).to receive(:heartbeat).with(no_args).once
      expect(runner.heartbeat).to eq(success: true, status: :ticked)
    end

    it 'skips an admitted heartbeat when the bound host closes before execution' do
      expect(host).to receive(:heartbeat).once.and_return(error: :not_started)
      expect(Legion::Dispatch).not_to receive(:submit)
      result = actor.runner do
        Legion::Settings.with_overlay({ client: { shutting_down: true } }) { runner.heartbeat }
      end
      expect(result).to eq(success: false, status: 'task.skipped', reason: :shutting_down)
    end

    it 'does not run standalone phases when the host detaches after timer admission' do
      expect(Legion::Extensions::Tick::Runners::Orchestrator).not_to receive(:execute_tick)
      result = actor.runner do
        binding_helper.bind!(operation: nil)
        Legion::Settings.with_overlay({ client: { shutting_down: true } }) { runner.heartbeat }
      end
      expect(result).to eq(success: false, status: 'task.skipped', reason: :shutting_down)
    end

    it 'only skips a stale heartbeat when shutdown is confirmed' do
      allow(host).to receive(:heartbeat).and_return(error: :stale_heartbeat)
      expect(runner.heartbeat).to eq(success: false, status: :stale_heartbeat)
      Legion::Settings.with_overlay({ client: { shutting_down: true } }) do
        expect(runner.heartbeat).to eq(success: false, status: 'task.skipped', reason: :shutting_down)
      end
    end

    it 'keeps genuine host errors and a stopped host outside shutdown visible' do
      allow(host).to receive(:heartbeat).and_return({ error: :not_started }, { error: :contained })
      expect(runner.heartbeat).to eq(success: false, status: :not_started)
      Legion::Settings.with_overlay({ client: { shutting_down: true } }) do
        expect(runner.heartbeat).to eq(success: false, status: :contained)
      end
    end

    it 'preserves an actual dispatch receipt when the host closes after submission' do
      goals
      allow(host).to receive(:heartbeat) do |&submit|
        submit.call(**job)
        { error: :not_started }
      end
      expect(Legion::Dispatch).to receive(:submit).twice.and_return(true, false)
      Legion::Settings.with_overlay({ client: { shutting_down: true } }) do
        expect(runner.heartbeat).to eq(success: true, status: :queued)
        expect(runner.heartbeat).to eq(success: false, status: :rejected)
      end
    end

    it 'reports an overlapping heartbeat with the canonical transport skip status' do
      allow(host).to receive(:heartbeat).and_return(status: :skipped, reason: :in_flight, results: { private: true })
      expect(Legion::Extensions::Tick::Runners::Orchestrator).not_to receive(:execute_tick)
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(Legion::Ingress).not_to receive(:run)
      result = runner.heartbeat
      expect(result).to eq(success: true, status: 'task.skipped', reason: :in_flight)
      expect(result[:status]).to eq('task.skipped')
    end

    it 'preserves failed outcomes without copying host reasons' do
      allow(host).to receive(:heartbeat).and_return(
        { success: false, status: :deferred, reason: :uncommitted_journal },
        { success: false, status: :skipped, reason: :in_flight }
      )
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :deferred)
      expect(runner.heartbeat).to eq(success: false, status: :skipped)
    end

    it 'preserves an actual dispatch receipt when the host also reports an overlap' do
      goals
      allow(host).to receive(:heartbeat) do |&submit|
        submit.call(**job)
        { status: :skipped, reason: :in_flight }
      end
      expect(Legion::Dispatch).to receive(:submit).twice.and_return(true, false)
      expect(runner.heartbeat).to eq(success: true, status: :queued)
      expect(runner.heartbeat).to eq(success: false, status: :rejected)
    end

    it 'queues only the idle tick arguments and lets Ingress create the task' do
      queue = []
      target = goals
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job, identity: 'reader', tenant_id: 'untrusted', context: { trace: 'private' })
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
        generate_task: true, check_subtask: true, principal: nil
      ).once
    end

    it 'takes the tenant only from the host data settings and keeps it outside Executive arguments' do
      target = goals
      queue = []
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job, tenant_id: 'forged')
        {}
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).to receive(:run).with(
        runner_class: target, function: 'advance', source: 'lex-tick', payload: { args: job, tenant_id: 'local' },
        generate_task: true, check_subtask: true, principal: nil
      ).once

      Legion::Settings.with_overlay(data: { tenant_id: 'local' }) do
        expect(runner.heartbeat(tenant_id: 'caller')).to eq(success: true, status: :queued)
        queue.fetch(0).call
      end
    end

    it 'releases queued goal work when the host changes tenant before pickup' do
      goals
      queue = []
      releases = []
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).not_to receive(:run)
      [nil, 'local'].each do |scope|
        Legion::Settings.with_overlay(data: { tenant_id: scope }) do
          binding_helper.submit_work(operation: binding_helper.operation, release: -> { releases << scope }, **job)
        end
      end
      Legion::Settings.with_overlay(data: { tenant_id: 'other' }) { queue.each(&:call) }
      expect(releases).to eq([nil, 'local'])
    end

    it 'rejects malformed host scope before admission and releases each operation once' do
      goals
      releases = []
      invalid = ['', ' ', false, 9, %w[first second]]
      expect(Legion::Dispatch).not_to receive(:submit)
      invalid.each do |value|
        Legion::Settings.with_overlay(data: { tenant_id: value }) do
          expect do
            binding_helper.submit_work(operation: binding_helper.operation, release: -> { releases << value }, **job)
          end.to raise_error(ArgumentError, /data\.tenant_id/)
        end
      end
      expect(releases).to eq(invalid)
    end

    it 'preserves preparation-only requests and lets the original worker exception propagate' do
      goals
      queue = []
      audit = job.merge(prepare_only: true)
      allow(host).to receive(:heartbeat) do |&idle|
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
      expect(binding_helper.log).to receive(:warn).with('[tick] action=submit kind=goal status=rejected reason=dispatch_refused')
      expect(binding_helper.log).not_to receive(:info)
      releases = []
      allow(host).to receive(:heartbeat) { |&idle|
        idle.call(**job) { releases << :rejected }
        {}
      }
      allow(Legion::Dispatch).to receive(:submit).and_return(false)
      expect(Legion::Ingress).not_to receive(:run)
      expect(runner.heartbeat).to eq(success: false, status: :rejected)
      expect(releases).to eq([:rejected])
    end

    it 'discards a queued callback on host replacement and releases the original handoff' do
      goals
      expect(binding_helper.log).to receive(:info).with('[tick] action=submit kind=goal status=queued').once
      expect(binding_helper.log).to receive(:debug) { |&message| expect(message.call).to include('action=pickup', 'reason=stale_binding') }
      releases = []
      queue = []
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job) { releases << :released }
        {}
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).not_to receive(:run)
      expect(runner.heartbeat).to eq(success: true, status: :queued)
      binding_helper.bind!(operation: -> { raise 'other boot' })
      queue.first.call
      expect(releases).to eq([:released])
    end

    it 'distinguishes Ingress refusal from queue acceptance without copying job or error payloads' do
      goals
      queue = []
      result = { success: false, status: 'task.blocked', error: { code: 'private', message: 'private' } }
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      allow(Legion::Ingress).to receive(:run).and_return(result)
      expect(binding_helper.log).to receive(:info).with('[tick] action=submit kind=goal status=queued').ordered
      expect(binding_helper.log).to(receive(:debug).ordered do |&message|
        expect(message.call).to match(/\A\[tick\] action=pickup kind=goal queue_ms=\d+\.\d+\z/)
      end)
      expect(binding_helper.log).to receive(:warn).with('[tick] action=ingress kind=goal status=blocked').ordered
      expect(binding_helper.submit_work(operation: binding_helper.operation, release: nil, **job)).to eq(success: true, status: :queued)
      expect(queue.first.call).to equal(result)
    end

    it 'requires operation_id at the submission boundary' do
      expect do
        binding_helper.submit_work(operation: binding_helper.operation, release: nil, kind: :dream)
      end.to raise_error(ArgumentError, /operation_id/)
    end

    it 'revokes only the callback belonging to the departing host' do
      original = binding_helper.operation
      replacement = -> { {} }
      binding_helper.bind!(operation: replacement)
      expect(binding_helper.unbind!(operation: original)).to be(false)
      expect(binding_helper.operation).to equal(replacement)
      expect(binding_helper.unbind!(operation: replacement)).to be(true)
      expect(binding_helper.unbind!(operation: replacement)).to be(false)
      expect(binding_helper.unbind!(operation: nil)).to be(false)
      expect(binding_helper.operation).to be_nil
    end

    it 'drops a queued handoff even if another boot reinstalls the original callable' do
      goals
      operation = binding_helper.operation
      tasks = []
      released = []
      allow(Legion::Dispatch).to receive(:submit) { |&work| tasks << work }
      expect(Legion::Ingress).not_to receive(:run)
      receipt = binding_helper.submit_work(operation: operation, release: -> { released << true }, **job)
      expect(receipt).to include(status: :queued)
      expect(binding_helper.unbind!(operation: operation)).to be(true)
      binding_helper.bind!(operation: operation)
      tasks.fetch(0).call
      expect(released).to eq([true])
    end

    it 'releases a failed synchronous dispatch once and preserves its error' do
      goals
      released = []
      failure = IOError.new('synchronous worker failed')
      allow(Legion::Dispatch).to receive(:submit).and_yield
      allow(Legion::Ingress).to receive(:run).and_raise(failure)
      expect do
        binding_helper.submit_work(operation: binding_helper.operation, release: -> { released << true }, **job)
      end.to(raise_error { |error| expect(error).to equal(failure) })
      expect(released).to eq([true])
    end

    it 'routes only an opaque dream reference to the fixed Language operation and never chains its result' do
      target = stub_const('Legion::Extensions::Agentic::Language::Runners::Dream', Module.new)
      queue = []
      releases = []
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job, kind: :dream, owner: 'private', function: 'other', body: 'private') { releases << :released }
        {}
      end
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).to receive(:run).with(
        runner_class: target, function: 'review', source: 'lex-tick', payload: { args: { operation_id: job[:operation_id] } },
        generate_task: true, check_subtask: false, principal: nil
      ).once.and_return(status: 'task.blocked', success: false)
      Legion::Settings.with_overlay(data: { tenant_id: 'local' }) do
        expect(runner.heartbeat).to eq(success: true, status: :queued)
        queue.fetch(0).call
      end
      expect(releases).to eq([:released])
    end

    it 'checks the same registration before a manual dream and again before worker delivery' do
      target = stub_const('Legion::Extensions::Agentic::Language::Runners::Dream', Module.new)
      principal = stub_const('Legion::Rbac::Principal', Class.new).new
      operator = binding_helper.operation
      expect(binding_helper.ready_for_dream?(operation: operator)).to be(false)
      released = []
      release = -> { released << :done }
      queue = []
      allow(Legion::Dispatch).to receive(:submit) { |&callback| queue << callback }
      allow(Legion::Ingress).to receive(:run).and_return(status: 'task.completed')
      expect(binding_helper.ready_for_dream?(operation: operator)).to be(true)
      request = { operation: operator, release: release, kind: :dream, operation_id: job[:operation_id], principal: principal }
      expect(binding_helper.submit_work(**request, owner: 'private', mode: :forced)).to include(success: true, status: :queued)
      queue.shift.call
      expect(Legion::Ingress).to have_received(:run).with(
        runner_class: target, function: 'review', source: 'lex-tick', payload: { args: job.slice(:operation_id) },
        generate_task: true, check_subtask: false, principal: principal
      ).once
      expect(binding_helper.submit_work(**request)).to include(success: true, status: :queued)
      binding_helper.bind!(operation: -> { raise 'replacement' })
      expect(binding_helper.ready_for_dream?(operation: operator)).to be(false)
      expect(binding_helper.submit_work(**request)).to include(success: false, status: :unavailable)
      queue.shift.call
      expect(Legion::Ingress).to have_received(:run).once
      expect(released.size).to eq(3)
    end

    it 'refuses an unbound scheduler and releases a failed handoff without calling Ingress' do
      stub_const('Legion::Extensions::Agentic::Language::Runners::Dream', Module.new)
      operator = binding_helper.operation
      releases = []
      request = { release: -> { releases << :done }, kind: :dream, operation_id: job[:operation_id] }
      allow(Legion::Dispatch).to receive(:submit).and_raise(IOError, 'queue unavailable')
      expect(Legion::Ingress).not_to receive(:run)
      expect { binding_helper.submit_work(operation: operator, **request) }.to raise_error(IOError, 'queue unavailable')
      binding_helper.bind!(operation: nil)
      expect(binding_helper.ready_for_dream?(operation: nil)).to be(false)
      expect(binding_helper.submit_work(operation: nil, **request)).to include(success: false, status: :unavailable)
      expect(Legion::Dispatch).to have_received(:submit).once
      expect(releases.length).to eq(2)
    end

    it 'preserves a failed host result when no job could be submitted' do
      allow(host).to receive(:heartbeat).and_return(success: false, status: :failed, results: { private: true })
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :failed)
    end

    it 'does not submit when the host has no Executive runner' do
      hide_const('Legion::Extensions::Agentic::Executive::Runners::Goals')
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job)
        {}
      end
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :unavailable)
    end

    it 'uses the standalone orchestrator on a router' do
      binding_helper.bind!(operation: nil)
      expect(host).not_to receive(:heartbeat)
      expect(runner.heartbeat).to include(status: :standalone)
    end

    it 'logs the returned host error without exposing private context or submitting an Executive job' do
      allow(host).to receive(:heartbeat).and_return(error: :contained, identity: 'reader', results: { private: true })
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.log).to receive(:warn).with('[tick] action=heartbeat status=failed reason=host_error error=contained')
      expect(runner.heartbeat).to eq(success: false, status: :contained)
    end

    it 'reports a stale dream without credit, private context or a follow-up job' do
      allow(host).to receive(:heartbeat).and_return(status: :skipped, reason: :stale_dream, identity: 'reader', results: { private: true })
      expect(Legion::Dispatch).not_to receive(:submit)
      expect(runner.heartbeat).to eq(success: false, status: :stale_dream)
    end

    it 'submits at most one Executive handoff from a heartbeat' do
      goals
      released = []
      allow(host).to receive(:heartbeat) do |&idle|
        2.times { idle.call(**job) { released << :original } }
        idle.call(**job, operation_id: 'f' * 64) { released << :duplicate }
        { mode: :dormant }
      end
      expect(Legion::Dispatch).to receive(:submit).once.and_return(true)
      expect(runner.heartbeat).to eq(success: true, status: :queued)
      expect(released).to eq([:duplicate])
    end

    it 'rejects nonopaque references and untyped authority from the host before queue admission' do
      goals
      rejected = []
      expect(Legion::Dispatch).not_to receive(:submit)
      [{ operation_id: 'private' }, { principal: { id: 'untrusted' } }].each do |invalid|
        allow(host).to receive(:heartbeat) do |&idle|
          idle.call(**job, **invalid) { rejected << invalid }
          {}
        end
        expect(runner.heartbeat).to eq(success: false, status: :invalid)
      end
      expect(rejected.size).to eq(2)
    end

    it 'preserves a native principal supplied by the bound operator and ignores caller identity arguments' do
      goals
      principal = stub_const('Legion::Rbac::Principal', Class.new).new
      allow(host).to receive(:heartbeat) do |&idle|
        idle.call(**job, principal: principal)
        {}
      end
      queue = []
      allow(Legion::Dispatch).to receive(:submit) { |&operation| queue << operation }
      expect(Legion::Ingress).to receive(:run).with(hash_including(principal: principal, payload: { args: job }))
      expect(runner.heartbeat(principal: 'forged')).to eq(success: true, status: :queued)
      queue.fetch(0).call
    end

    it 'does not hide the original heartbeat exception' do
      error = NoMethodError.new('missing callback')
      allow(host).to receive(:heartbeat).and_raise(error)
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
