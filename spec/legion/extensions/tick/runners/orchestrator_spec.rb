# frozen_string_literal: true

require 'legion/extensions/tick/client'

RSpec.describe Legion::Extensions::Tick::Runners::Orchestrator do
  let(:client) { Legion::Extensions::Tick::Client.new }

  def advance_clock_by(seconds:, **)
    clock = 0.0
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock += seconds }
  end

  it 'declares local, non-tool contracts for the complete runner surface' do
    expect(described_class.public_instance_methods(false)).to contain_exactly(
      :execute_tick, :evaluate_mode_transition, :idle_transition, :tick_status, :set_mode
    )
    described_class.public_instance_methods(false).each do |name|
      definition = described_class.definition_for(name)
      expect(definition).to include(remote_invocable: false, mcp_exposed: false)
      expect(definition[:outputs]).to include(success: { type: :boolean })
    end
    expect(described_class.definition_for(:set_mode)[:inputs]).to include(mode: { type: :symbol, required: true })
    expect(described_class.definition_for(:idle_transition)[:outputs]).to include(due: { type: :boolean }, mode: { type: :symbol })
    expect(described_class.definition_for(:execute_tick)[:outputs]).to include(elapsed: { type: :float }, budget: { type: :float })
  end

  it 'returns an explicit success flag on all normal runner results' do
    expect(client.execute_tick(trace: 'example')).to include(success: true)
    expect(client.evaluate_mode_transition).to include(success: true, transitioned: false)
    expect(client.evaluate_mode_transition(signals: [{ salience: 0.25 }])).to include(success: true, transitioned: true)
    expect(client.set_mode(mode: :dormant)).to eq(success: true, mode: :dormant)
    expect(client.idle_transition).to include(success: true)
    expect(client.tick_status).to include(success: true)
  end

  it 'blocks remote subscriptions and keeps exposure predicates out of the runner catalog' do
    expect(Legion::Extensions::Tick.remote_invocable?).to be(false)
    expect(Legion::Extensions::Tick.mcp_tools?).to be(false)
    expect(described_class.methods(false)).to be_empty
  end

  describe '#idle_transition' do
    it 'reports a due transition at debug level without logging empty polls or applying the transition' do
      now = Time.now.utc
      allow(Time).to receive(:now) { now }
      client.execute_tick(signals: [{ source_type: :human_direct, value: 'private input' }])
      events = []
      allow(client.log).to receive(:debug) { |&message| events << message.call }
      expect(client.log).not_to receive(:info)
      3.times { expect(client.idle_transition).to include(due: false) }
      expect(events).to be_empty
      now += Legion::Extensions::Tick.default_settings[:active_timeout]
      expect(client.idle_transition).to include(due: true, mode: :sentinel)
      expect(events).to eq(['[tick] action=idle_transition due=true current=full_active target=sentinel reason=threshold'])
      expect(client.tick_status).to include(mode: :full_active, tick_count: 1)
      expect(events.last).to eq('[tick] action=tick_status mode=full_active tick=1 phases=16')
    end

    it 'distinguishes an override from an already active dream' do
      active = Legion::Extensions::Tick::Client.new(mode: :dormant_active)
      client.set_mode(mode: :sentinel)
      expect(client.log).to receive(:debug) { |&message| expect(message.call).to include('target=sentinel reason=forced') }
      expect(active.log).to receive(:debug) { |&message| expect(message.call).to include('target=dormant_active reason=dream_active') }
      expect(client.idle_transition).to include(due: true, mode: :sentinel)
      expect(active.idle_transition).to include(due: true, mode: :dormant_active)
    end

    it 'uses the same idle and backoff clocks as execution without advancing the tick' do
      now = Time.now.utc
      started = now
      timing = Legion::Extensions::Tick.default_settings
      allow(Time).to receive(:now) { now }
      expect(client.idle_transition).to eq(success: true, due: false, mode: :dormant)
      client.execute_tick(signals: [{ source_type: :human_direct }])
      expect(client.idle_transition).to eq(success: true, due: false, mode: :full_active)
      now = started + timing[:active_timeout]
      expect(client.idle_transition).to eq(success: true, due: true, mode: :sentinel)
      expect(client.tick_status).to include(tick_count: 1, mode: :full_active)
      expect(client.execute_tick[:mode]).to eq(:sentinel)
      expect(client.idle_transition[:due]).to be(false)
      now = started + timing[:sentinel_to_dream_threshold]
      expect(client.idle_transition).to eq(success: true, due: true, mode: :dormant_active)
      expect(client.execute_tick[:phases_scheduled]).to include(:dream_narration)
      expect(client.idle_transition[:due]).to be(false)
      now += timing[:dream_backoff_interval]
      expect(client.idle_transition[:due]).to be(true)
    end

    it 'predicts the same demotion as execution when an active client has no prior signal history' do
      active = Legion::Extensions::Tick::Client.new(mode: :full_active)
      expect(active.idle_transition).to eq(success: true, due: true, mode: :sentinel)
      expect(active.tick_status).to include(mode: :full_active, tick_count: 0)
      expect(active.execute_tick).to include(mode: :sentinel, tick_number: 1)
    end

    it 'leaves a forced dream available to execute exactly once' do
      client.set_mode(mode: :dormant_active)
      2.times { expect(client.idle_transition[:due]).to be(true) }
      expect(client.execute_tick[:phases_scheduled]).to include(:dream_narration)
      expect(client.idle_transition[:due]).to be(false)
    end
  end

  describe '#execute_tick' do
    let(:dream_handlers) do
      Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.to_h do |phase|
        [phase, ->(**) { { status: :completed, meaningful: true } }]
      end
    end

    before do
      allow(client.send(:tick_state)).to receive(:seconds_since_signal).and_return(60.0)
    end

    it 'executes phases for current mode' do
      result = client.execute_tick
      expect(result[:mode]).to eq(:dormant)
      expect(result[:phases_executed]).to include(:memory_consolidation)
    end

    it 'increments tick number' do
      r1 = client.execute_tick
      r2 = client.execute_tick
      expect(r2[:tick_number]).to eq(r1[:tick_number] + 1)
    end

    it 'uses phase handlers when provided' do
      handler_called = false
      handlers = {
        memory_consolidation: lambda { |**|
          handler_called = true
          { status: :ok }
        }
      }
      client.execute_tick(phase_handlers: handlers)
      expect(handler_called).to be true
    end

    it 'passes extra execution context through to phase handlers' do
      seen = nil
      handlers = {
        memory_consolidation: lambda { |partner_observations: nil, **|
          seen = partner_observations
          { status: :ok }
        }
      }

      client.execute_tick(
        phase_handlers:       handlers,
        partner_observations: [{ identity: 'partner-1' }]
      )

      expect(seen).to eq([{ identity: 'partner-1' }])
    end

    it 'keeps supplied context from replacing the running state and earlier phase results' do
      handler = lambda do |state:, prior_results:, **|
        expect(state).to equal(client.send(:tick_state))
        expect(prior_results).to be_empty
        { status: :completed }
      end
      client.execute_tick(phase_handlers: { memory_consolidation: handler }, state: :foreign, prior_results: { forged: true })
    end

    it 'reports no_handler for unhandled phases' do
      result = client.execute_tick
      expect(result[:results][:memory_consolidation][:status]).to eq(:no_handler)
    end

    it 'promotes to sentinel on incoming signals' do
      client.execute_tick(signals: [{ salience: 0.3 }])
      result = client.execute_tick(signals: [{ salience: 0.3 }])
      expect(result[:mode]).to eq(:sentinel)
    end

    it 'runs the full schedule for the first direct message and preserves the active cooldown' do
      signal = { source_type: :human_direct, salience: 0.0, value: 'hello', exchange_id: 'first' }
      handlers = {
        social_cognition: ->(signals:, **) { { observed: signals.first[:exchange_id] } },
        action_selection: ->(prior_results:, **) { { decided_for: prior_results.dig(:social_cognition, :observed) } }
      }
      result = client.execute_tick(signals: [signal], phase_handlers: handlers)

      expect(result[:mode]).to eq(:full_active)
      expect(result[:phases_executed]).to eq(Legion::Extensions::Tick::Helpers::Constants::PHASES)
      expect(result.dig(:results, :action_selection, :decided_for)).to eq('first')
      expect(client.execute_tick[:mode]).to eq(:full_active)
      allow(client.send(:tick_state)).to receive(:seconds_since_high_salience).and_return(301.0)
      expect(client.execute_tick[:mode]).to eq(:sentinel)
    end

    it 'promotes a dormant agent immediately for a high-salience non-human signal' do
      result = client.execute_tick(signals: [{ source_type: :sensor, salience: 0.9 }])

      expect(result[:mode]).to eq(:full_active)
      expect(result[:phases_executed]).to include(:action_selection)
    end

    it 'visits installation readiness once on the first direct turn and leaves it out of idle dreams' do
      checks = []
      handlers = {
        procedural_check: lambda { |**|
          checks << :read
          { scope: :installation, firmware_loaded: true }
        },
        action_selection: ->(prior_results:, **) { { readiness: prior_results.fetch(:procedural_check) } }
      }
      active = client.execute_tick(signals: [{ source_type: :human_direct, salience: 0.0 }], phase_handlers: handlers)
      expect(active).to include(scheduled_mode: :full_active, mode: :full_active)
      expect(active.dig(:results, :action_selection, :readiness)).to eq(scope: :installation, firmware_loaded: true)
      client.set_mode(mode: :dormant_active)
      expect(client.execute_tick(phase_handlers: handlers)[:phases_executed]).not_to include(:procedural_check)
      expect(checks).to eq([:read])
    end

    it 'lets a direct turn interrupt an automatic dream without waiting for a second message' do
      dreamer = Legion::Extensions::Tick::Client.new(mode: :dormant_active)
      result = dreamer.execute_tick(signals: [{ source_type: :human_direct, value: 'hello' }])

      expect(result[:mode]).to eq(:full_active)
      expect(result[:phases_executed]).to include(:social_cognition, :action_selection)
      expect(result[:phases_executed]).not_to include(:dream_narration)
      expect(dreamer.tick_status[:last_dream_completed_at]).to be_nil
    end

    it 'honors the full-active budget even on the first direct turn' do
      expect(client.log).to receive(:warn).with(a_string_including('action=deadline', 'budget_ms=5000', 'skipped=16', 'next_phase=sensory_processing'))
      advance_clock_by(seconds: 6.0)

      result = client.execute_tick(signals: [{ source_type: :human_direct, value: 'hello' }])

      expect(result[:phases_executed]).to be_empty
      expect(result[:phases_skipped]).to eq(Legion::Extensions::Tick::Helpers::Constants::PHASES)
    end

    it 'traces empty and active schedules at debug without routine messages at info or above' do
      [client, Legion::Extensions::Tick::Client.new(mode: :full_active)].each do |scheduler|
        events = []
        allow(scheduler.log).to receive(:debug) { |&message| events << message.call }
        expect(scheduler.log).not_to receive(:info)
        expect(scheduler.log).not_to receive(:warn)
        expect(scheduler.log).not_to receive(:error)
        signals = scheduler.equal?(client) ? [] : [{ source_type: :human_direct }]

        3.times { scheduler.execute_tick(signals: signals) }

        expect(events).to include(a_string_including('action=schedule mode=', "signals=#{signals.size}"),
                                  a_string_including('action=phase', 'status=no_handler'),
                                  a_string_including('action=schedule tick=3', 'unvisited=0'))
      end
    end

    it 'traces phases lazily without reporting arbitrary handler values' do
      events = []
      allow(client.log).to receive(:debug) { |&message| events << message.call }
      allow(client.log).to receive(:info) { |message| events << message }
      allow(client.log).to receive(:warn) { |message| events << message }

      failure = { status: 'private status', success: false, error: 'private exception' }
      handlers = { sensory_processing: ->(**) { failure } }
      result = client.execute_tick(signals: [{ source_type: :human_direct, value: 'private content' }], phase_handlers: handlers,
                                   identity: 'private identity', enabled_optional_phases: [:global_workspace])
      expect(result.dig(:results, :sensory_processing)).to equal(failure)
      expect(events).to include(a_string_including('phase=sensory_processing status=starting'),
                                a_string_including('phase=sensory_processing status=failed elapsed_ms='),
                                a_string_including('phase=global_workspace status=unavailable reason=missing_handler'),
                                a_string_including('action=schedule', 'visited=17', 'elapsed_ms='))
      expect(events.join).not_to include('private')
    end

    it 'honors an explicitly forced mode for exactly one tick' do
      client.set_mode(mode: :dormant)
      signals = [{ source_type: :human_direct, value: 'hello' }]

      expect(client.execute_tick(signals: signals)[:mode]).to eq(:dormant)
      expect(client.execute_tick(signals: signals)[:mode]).to eq(:full_active)
    end

    it 'honors a forced mode for one tick before allowing human promotion' do
      client.set_mode(mode: :sentinel)
      signals = [{ source_type: :human_direct, salience: 0.1 }]

      expect(client.execute_tick(signals: signals)[:phases_executed]).not_to include(:action_selection)
      expect(client.execute_tick(signals: signals)[:phases_executed]).to include(:action_selection)
    end

    it 'completes one dormant_active dream cycle and backs off to dormant' do
      client.set_mode(mode: :dormant_active)

      result = client.execute_tick(phase_handlers: dream_handlers)

      expect(result[:phases_executed]).to eq(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES)
      expect(result[:mode]).to eq(:dormant)
      expect(client.tick_status[:last_dream_completed_at]).not_to be_nil
    end

    it 'does not immediately restart a completed dream cycle on the next heartbeat' do
      state = client.send(:tick_state)
      allow(state).to receive(:seconds_since_signal).and_return(1801.0)

      client.set_mode(mode: :dormant_active)
      client.execute_tick(phase_handlers: dream_handlers)
      result = client.execute_tick

      expect(result[:mode]).to eq(:dormant)
      expect(result[:phases_executed]).to eq([:memory_consolidation])
    end

    it 'reports expected dream skips separately while preserving the public result and retry interval' do
      entries = []
      allow(client.log).to receive(:info) { |message| entries << message }
      allow(client.log).to receive(:debug) { |&message| entries << message.call }
      client.send(:tick_state).record_signal
      client.set_mode(mode: :dormant_active)
      handlers = dream_handlers.transform_values { ->(**) { { status: :skipped, meaningful: false } } }
      handlers[:consolidation_commit] = ->(**) { { status: :deferred, reason: :background_consolidation_actor } }
      handlers[:knowledge_promotion] = ->(**) { { status: :unavailable, meaningful: false } }
      handlers[:dream_narration] = ->(**) { { skip: true, reason: :no_dream_content } }
      result = client.execute_tick(phase_handlers: handlers)

      skipped = handlers.keys - %i[consolidation_commit knowledge_promotion]
      summary = entries.find { |line| line.include?('dream cycle deferred') }
      expect(summary).to include("skipped=#{skipped}", 'deferred=[:consolidation_commit]', 'unavailable=[:knowledge_promotion]')
      expect(summary).not_to include('failed=', 'budget_skipped=')
      expect(entries).to include(a_string_including('visited=10 unvisited=0'))
      expect(result).to include(success: true, scheduled_mode: :dormant_active, mode: :dormant, phases_executed: handlers.keys, phases_skipped: [])
      expect(result.dig(:results, :dream_narration)).to eq(skip: true, reason: :no_dream_content)
      clock = client.idle_clock
      expect(clock[:last_dream_completed_at]).to be_nil
      settings = Legion::Settings[:extensions][:tick]
      retry_at = Legion::Extensions::Tick::Helpers::Timing.next_dream_at(clock: clock, timing: settings)
      expect(retry_at).to eq(Time.at(0, clock[:last_dream_deferred_at], :microsecond) + settings[:dream_retry_interval])
    end

    it 'warns on genuine failures even when an error accompanies a skip and preserves each returned status' do
      entries = []
      warnings = []
      allow(client.log).to receive(:info) { |message| entries << message }
      allow(client.log).to receive(:warn) { |message| warnings << message }
      client.set_mode(mode: :dormant_active)
      handlers = dream_handlers.except(:memory_audit).merge(
        association_walk:       ->(**) {},
        identity_entropy_check: ->(**) { { status: :partial } },
        dream_reflection:       ->(**) { { status: :timeout } },
        partner_reflection:     ->(**) { { status: :skipped, error: :provider_failed } },
        dream_narration:        ->(**) { { success: false } }
      )
      result = client.execute_tick(phase_handlers: handlers)
      summary = entries.find { |line| line.include?('dream cycle deferred') }
      expect(summary).to include('no_handler=[:memory_audit]', 'no_result=[:association_walk]', 'partial=[:identity_entropy_check]',
                                 'failed=[:dream_reflection, :partner_reflection, :dream_narration]')
      expect(warnings).to contain_exactly(a_string_including('phase=dream_reflection status=timeout'),
                                          a_string_including('phase=partner_reflection status=failed'),
                                          a_string_including('phase=dream_narration status=failed'))
      expect(result.dig(:results, :partner_reflection)).to eq(status: :skipped, error: :provider_failed)
      expect(client.tick_status[:last_dream_completed_at]).to be_nil
      expect(client.tick_status[:last_dream_deferred_at]).not_to be_nil
    end

    it 'backs off to dormant when a dream phase fails' do
      client.set_mode(mode: :dormant_active)

      result = client.execute_tick(phase_handlers: dream_handlers.merge(dream_narration: ->(**) { { status: :error } }))

      expect(result[:mode]).to eq(:dormant)
      expect(result[:results][:dream_narration][:status]).to eq(:error)
      expect(client.tick_status[:last_dream_completed_at]).to be_nil
      expect(client.tick_status[:last_dream_deferred_at]).not_to be_nil
    end

    it 'backs off to dormant when the dream tick budget is exhausted before all phases run' do
      advance_clock_by(seconds: 6.0)
      entries = []
      allow(client.log).to receive(:info) { |message| entries << message }

      client.set_mode(mode: :dormant_active)
      result = client.execute_tick

      expect(result[:mode]).to eq(:dormant)
      expect(result[:phases_executed]).to be_empty
      expect(result[:phases_skipped]).to eq(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES)
      expect(entries).to include(a_string_including("budget_skipped=#{result[:phases_skipped]}"))
      expect(entries.join).not_to include('failed=')
      expect(client.tick_status[:last_dream_completed_at]).to be_nil
      expect(client.tick_status[:last_dream_deferred_at]).not_to be_nil
    end

    it 'backs off an unhandled dream without claiming completion' do
      state = client.send(:tick_state)
      allow(state).to receive(:seconds_since_signal).and_return(1801.0)
      client.set_mode(mode: :dormant_active)

      client.execute_tick
      expect(client.tick_status[:last_dream_completed_at]).to be_nil
      expect(client.execute_tick[:phases_executed]).to eq([:memory_consolidation])
    end

    it 'does not mark missing, empty, partial, deferred or unsuccessful dream results complete' do
      [nil, {}, { status: :partial }, { status: :deferred }, { success: false }, { meaningful: false }].each do |entry|
        dreamer = Legion::Extensions::Tick::Client.new(mode: :dormant_active)
        handlers = dream_handlers.merge(dream_reflection: ->(**) { entry })
        dreamer.execute_tick(phase_handlers: handlers)
        expect(dreamer.tick_status[:last_dream_completed_at]).to be_nil
        expect(dreamer.tick_status[:last_dream_deferred_at]).not_to be_nil
      end
    end

    it 'does not immediately repeat earlier dream effects when a later phase raises' do
      allow(client.send(:tick_state)).to receive(:seconds_since_signal).and_return(1801.0)
      calls = []
      failure = RuntimeError.new('failed association')
      handlers = dream_handlers.merge(
        memory_audit:     ->(**) { calls << :audit },
        association_walk: ->(**) { raise failure }
      )
      client.set_mode(mode: :dormant_active)

      expect(client).to receive(:handle_exception).with(failure, level: :error, handled: false, operation: 'tick.orchestrator.execute_tick',
                                                               tick: 1, mode: :dormant_active).once
      expect { client.execute_tick(phase_handlers: handlers) }.to raise_error(RuntimeError) do |error|
        expect(error).to equal(failure)
        expect(error.backtrace.first).to include('orchestrator_spec.rb')
      end
      expect(client.tick_status[:last_dream_completed_at]).to be_nil
      expect(client.tick_status[:last_dream_deferred_at]).not_to be_nil
      expect(client.execute_tick(phase_handlers: handlers)[:phases_executed]).to eq([:memory_consolidation])
      expect(calls).to eq([:audit])
    end

    it 'supplies measured seconds only to regulation and reports the final overrun' do
      expect(client.log).to receive(:warn).with(a_string_including('action=deadline', 'elapsed_ms=5600', 'skipped=1', 'next_phase=post_tick_reflection'))
      now = 0.0
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
      seen = {}
      handlers = {
        sensory_processing:     lambda { |**args|
          seen[:before] = args.slice(:elapsed, :budget)
          now = 4.8
          { status: :completed }
        },
        homeostasis_regulation: lambda { |**args|
          seen[:regulation] = args.slice(:elapsed, :budget)
          now = 5.6
          { status: :completed }
        }
      }
      result = client.execute_tick(signals: [{ source_type: :human_direct }], phase_handlers: handlers, elapsed: 99, budget: 500)
      expect(seen).to eq(before: {}, regulation: { elapsed: 4.8, budget: 5.0 })
      expect(result).to include(elapsed: 5.6, budget: 5.0)
      expect(result[:phases_skipped]).to include(:post_tick_reflection)
    end

    it 'uses monotonic time even when the wall clock steps backwards' do
      instant = Time.utc(2026, 10, 29)
      allow(Time).to receive(:now).and_return(instant)
      handler = lambda do |**|
        allow(Time).to receive(:now).and_return(instant - 3600)
        { status: :ok }
      end

      result = client.execute_tick(phase_handlers: { memory_consolidation: handler })
      expect(result[:elapsed]).to be >= 0
      expect(result[:elapsed]).to be < 1.0
    end
  end

  describe 'live operating settings' do
    let(:policy) { Legion::Extensions::Tick.default_settings }

    around do |example|
      previous = Legion::Settings[:extensions][:tick]
      Legion::Settings[:extensions][:tick] = policy
      example.run
    ensure
      Legion::Settings[:extensions][:tick] = previous
    end

    it 'uses one settings snapshot for signal tracking, promotion and the tick budget' do
      policy[:high_salience_threshold] = 0.9
      policy[:tick_budgets][:full_active] = 0.1
      expect(client.send(:tick_state)).to receive(:settings).once.and_call_original
      advance_clock_by(seconds: 0.2)
      result = client.execute_tick(signals: [{ salience: 0.9 }], tick_budgets: { full_active: 5.0 })
      expect(result).to include(mode: :full_active, phases_executed: [])
      expect(result[:phases_skipped]).to eq(Legion::Extensions::Tick::Helpers::Constants::PHASES)
      expect(client.tick_status[:last_high_salience_at]).to be_a(Time)
    end

    it 'reads the Tick scope on a foreign runner host and does not modify its settings' do
      host = Object.new.extend(described_class)
      allow(host).to receive(:settings).and_raise('wrong receiver')
      Legion::Settings.with_overlay({ extensions: { tick: { high_salience_threshold: 0.95, tick_budgets: { sentinel: 0.1 } } } }) do
        advance_clock_by(seconds: 0.2)
        expect(host.execute_tick(signals: [{ salience: 0.9 }])).to include(mode: :sentinel, phases_executed: [])
      end
      expect(host.execute_tick(signals: [{ salience: 0.9 }])).to include(mode: :full_active)
      expect(policy).to eq(Legion::Extensions::Tick.default_settings)
    end

    it 'honors changes to thresholds and active cooldowns between ticks on the same client' do
      policy.merge!(high_salience_threshold: 0.95, active_timeout: 2)
      expect(client.execute_tick(signals: [{ salience: 0.9 }])[:mode]).to eq(:sentinel)
      expect(client.tick_status[:last_high_salience_at]).to be_nil
      policy[:high_salience_threshold] = 0.9
      expect(client.execute_tick(signals: [{ salience: 0.9 }])[:mode]).to eq(:full_active)
      allow(client.send(:tick_state)).to receive(:seconds_since_high_salience).and_return(1.5)
      expect(client.execute_tick[:mode]).to eq(:full_active)
      policy[:active_timeout] = 1.5
      expect(client.execute_tick[:mode]).to eq(:sentinel)
    end

    it 'promotes direct turns even at a high threshold but never promotes an empty tick' do
      policy[:high_salience_threshold] = 0
      expect(client.execute_tick[:mode]).to eq(:dormant)
      policy[:high_salience_threshold] = 1
      expect(client.execute_tick(signals: [{ source_type: :human_direct, salience: 0.0 }])[:mode]).to eq(:full_active)
      expect(client.tick_status[:last_high_salience_at]).to be_a(Time)
    end

    it 'uses live sentinel windows and gives dormancy precedence when both thresholds have elapsed' do
      policy.merge!(sentinel_to_dream_threshold: 8, sentinel_timeout: 12)
      state = client.send(:tick_state)
      allow(state).to receive(:seconds_since_signal).and_return(7.0, 8.0, 12.0)
      client.set_mode(mode: :sentinel)
      expect(client.evaluate_mode_transition).to include(transitioned: false)
      expect(client.evaluate_mode_transition).to include(new_mode: :dormant_active)
      client.set_mode(mode: :sentinel)
      expect(client.evaluate_mode_transition).to include(new_mode: :dormant)
    end

    it 'requires successful and deferred attempts to clear their respective intervals' do
      policy.merge!(dream_idle_threshold: 10, dream_backoff_interval: 5, dream_retry_interval: 3)
      now = Time.utc(2026, 2, 6)
      allow(Time).to receive(:now) { now }
      state = client.send(:tick_state)
      state.record_signal
      now += 9
      expect(client.evaluate_mode_transition).to include(transitioned: false)
      now += 1
      state.record_dream_completed
      now += 1
      state.record_dream_deferred
      now += 3
      expect(client.evaluate_mode_transition).to include(transitioned: false)
      state.record_dream_deferred
      now += 1
      expect(client.evaluate_mode_transition).to include(transitioned: false)
      now += 2
      expect(client.evaluate_mode_transition).to include(new_mode: :dormant_active)
    end

    it 'uses the configured budget for every mode, including a forced dream' do
      advance_clock_by(seconds: 0.1)
      Legion::Extensions::Tick::Helpers::Constants::MODES.each do |mode|
        policy[:tick_budgets][mode] = 0.05
        client.set_mode(mode: mode)
        result = client.execute_tick
        expect(result[:phases_executed]).to be_empty
        expect(result[:phases_skipped]).to eq(Legion::Extensions::Tick::Helpers::Constants::MODE_PHASES.fetch(mode))
      end
    end

    it 'rejects invalid timing before touching state or consuming the one-cycle override' do
      client.set_mode(mode: :dormant)
      snapshot = client.tick_status
      policy[:active_timeout] = 0
      expect { client.execute_tick(signals: [{ source_type: :human_direct }]) }.to raise_error(ArgumentError, /active_timeout/)
      expect(client.tick_status).to eq(snapshot)
      policy.replace(Legion::Extensions::Tick.default_settings)
      expect(client.execute_tick(signals: [{ source_type: :human_direct }])[:mode]).to eq(:dormant)
    end

    it 'keeps the same retention setting through dream cleanup even if a handler changes settings' do
      policy[:mode_history_limit] = 2
      client.set_mode(mode: :dormant_active)
      handler = lambda do |**|
        policy[:mode_history_limit] = 1
        { status: :completed }
      end
      client.execute_tick(phase_handlers: { memory_audit: handler })
      history = client.send(:tick_state).mode_history
      expect(history.map { |entry| entry[:mode] }).to eq(%i[dormant_active dormant])
      client.execute_tick(signals: [{ source_type: :human_direct }])
      expect(history.map { |entry| entry[:mode] }).to eq([:full_active])
    end

    it 'retains emergency promotion without consulting the ordinary timing policy' do
      policy[:tick_budgets][:dormant] = 99
      expect(client.evaluate_mode_transition(emergency: :extinction_protocol)).to include(new_mode: :full_active, reason: :emergency)
    end
  end

  describe 'optional phases' do
    let(:signals) { [{ source_type: :human_direct, salience: 0.2 }] }
    let(:options) { %i[global_workspace metacognition] }

    it 'does not schedule an unrequested handler and consumes a requested option only on that call' do
      handlers = { sensory_processing: ->(**) { { filtered: signals } }, global_workspace: ->(**) { { selected: 1 } } }
      client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: options)
      result = client.execute_tick(signals: signals, phase_handlers: handlers)

      expect(result[:phases_scheduled]).to eq(Legion::Extensions::Tick::Helpers::Constants::PHASES)
      expect(result[:results]).not_to have_key(:global_workspace)
    end

    it 'delivers the workspace result to action selection and reflection to metacognition exactly once' do
      scope = { identity: 'person', conversation_id: 'chat', exchange_id: 'turn' }
      handlers = {
        sensory_processing:   ->(signals:, **) { { filtered: signals } },
        global_workspace:     ->(prior_results:, **) { { selected: prior_results.dig(:sensory_processing, :filtered, 0) } },
        action_selection:     ->(prior_results:, **) { { decision: prior_results.dig(:global_workspace, :selected) } },
        post_tick_reflection: ->(**) { { cognitive_health: 0.8 } },
        metacognition:        lambda { |identity:, conversation_id:, exchange_id:, prior_results:, **|
          { health: prior_results.dig(:post_tick_reflection, :cognitive_health), identity: identity,
            conversation_id: conversation_id, exchange_id: exchange_id }
        }
      }
      result = client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: options * 2,
                                   partner_observations: [{ private: true }], identity: 'person', conversation_id: 'chat', exchange_id: 'turn')

      expect(result[:phases_scheduled].size).to eq(18)
      expect(result[:phases_scheduled].uniq).to eq(result[:phases_scheduled])
      expect(result.dig(:results, :action_selection, :decision)).to eq(signals.first)
      expect(result.dig(:results, :metacognition)).to include(scope.merge(health: 0.8))
      expect(result).to include(scope)
      expect(result).not_to have_key(:partner_observations)
    end

    it 'runs metacognition once after reflection even if the opt-in is repeated' do
      observations = []
      handlers = {
        post_tick_reflection: ->(**) { { cognitive_health: 0.8 } },
        metacognition:        lambda { |prior_results:, **|
          observations << prior_results.dig(:post_tick_reflection, :cognitive_health)
          { status: :completed }
        }
      }
      client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: %i[metacognition metacognition])

      expect(observations).to eq([0.8])
    end

    it 'does not run optional phases outside the full-active schedule' do
      %i[dormant dormant_active sentinel].each do |mode|
        client.set_mode(mode: mode)
        result = client.execute_tick(signals: signals, enabled_optional_phases: options)
        expect(result[:phases_scheduled] & options).to be_empty
      end
    end

    it 'reports an unavailable optional capability when its handler is absent' do
      result = client.execute_tick(signals: signals, enabled_optional_phases: [:metacognition])

      expect(result.dig(:results, :metacognition)).to include(status: :unavailable, reason: :missing_handler)
    end

    it 'defers optional work rather than consuming a failed prerequisite' do
      effects = []
      result = client.execute_tick(
        signals: signals, enabled_optional_phases: [:metacognition],
        phase_handlers: {
          post_tick_reflection: ->(**) { { success: false } },
          metacognition:        ->(**) { effects << :snapshot }
        }
      )

      expect(effects).to be_empty
      expect(result.dig(:results, :metacognition)).to include(status: :deferred, phases: [:post_tick_reflection])
    end

    it 'reports a missing optional runner separately from a missing prerequisite' do
      handlers = { metacognition: ->(**) { raise 'missing prerequisite' } }
      result = client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: options)

      expect(result.dig(:results, :global_workspace)).to include(status: :unavailable, reason: :missing_handler)
      expect(result.dig(:results, :metacognition)).to include(status: :deferred, reason: :missing_prerequisites,
                                                              phases: [:post_tick_reflection])
    end

    it 'does not consume a failed, partial or meaningless prerequisite' do
      [nil, {}, { success: false }, { status: :partial }, { status: :completed, meaningful: false }].each do |prerequisite|
        handlers = { sensory_processing: ->(**) { prerequisite }, global_workspace: ->(**) { raise 'should be deferred' } }
        result = client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: [:global_workspace])
        expect(result.dig(:results, :global_workspace)).to include(status: :deferred, phases: [:sensory_processing])
      end
    end

    it 'rejects malformed or unknown options without advancing the tick or consuming a forced mode' do
      client.set_mode(mode: :sentinel)
      [nil, :metacognition, ['metacognition'], [:dream_cycle]].each do |value|
        expect { client.execute_tick(signals: signals, enabled_optional_phases: value) }.to raise_error(ArgumentError)
      end

      expect(client.tick_status[:tick_count]).to eq(0)
      expect(client.execute_tick(signals: signals)[:mode]).to eq(:sentinel)
    end

    it 'honors the existing budget and reports optional work left unvisited' do
      advance_clock_by(seconds: 6.0)
      handlers = { metacognition: ->(**) { raise 'should be budget-skipped' } }
      result = client.execute_tick(signals: signals, phase_handlers: handlers, enabled_optional_phases: options)

      expect(result[:phases_skipped]).to eq(result[:phases_scheduled])
      expect(result[:phases_skipped]).to include(*options)
      expect(result[:results]).to be_empty
    end
  end

  describe '#evaluate_mode_transition' do
    it 'promotes dormant to sentinel on an ambient signal' do
      result = client.evaluate_mode_transition(signals: [{ salience: 0.1 }])
      expect(result[:transitioned]).to be true
      expect(result[:new_mode]).to eq(:sentinel)
    end

    it 'promotes sentinel to full_active on high salience' do
      client.set_mode(mode: :sentinel)
      result = client.evaluate_mode_transition(signals: [{ salience: 0.9 }])
      expect(result[:transitioned]).to be true
      expect(result[:new_mode]).to eq(:full_active)
    end

    it 'promotes sentinel to full_active on human interaction' do
      client.set_mode(mode: :sentinel)
      result = client.evaluate_mode_transition(signals: [{ source_type: :human_direct, salience: 0.3 }])
      expect(result[:transitioned]).to be true
      expect(result[:new_mode]).to eq(:full_active)
    end

    it 'promotes to full_active on emergency' do
      result = client.evaluate_mode_transition(emergency: :firmware_violation)
      expect(result[:transitioned]).to be true
      expect(result[:new_mode]).to eq(:full_active)
    end

    it 'does not transition without trigger when recently active' do
      state = client.send(:tick_state)
      allow(state).to receive(:seconds_since_signal).and_return(60.0)
      result = client.evaluate_mode_transition
      expect(result[:transitioned]).to be false
    end

    it 'does not enter dormant_active immediately on fresh boot' do
      result = client.evaluate_mode_transition
      expect(result[:transitioned]).to be false
      expect(result[:current_mode]).to eq(:dormant)
    end

    context 'dormant_active transitions' do
      it 'transitions dormant -> dormant_active after DREAM_IDLE_THRESHOLD with no signals' do
        state = client.send(:tick_state)
        allow(state).to receive(:seconds_since_signal).and_return(1801.0)
        result = client.evaluate_mode_transition
        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:dormant_active)
      end

      it 'transitions dormant -> sentinel when signals arrive (not dormant_active)' do
        state = client.send(:tick_state)
        allow(state).to receive(:seconds_since_signal).and_return(1801.0)
        result = client.evaluate_mode_transition(signals: [{ salience: 0.3 }])
        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:sentinel)
      end

      it 'transitions dormant_active -> full_active on high-salience signal' do
        client.set_mode(mode: :dormant_active)
        result = client.evaluate_mode_transition(signals: [{ salience: 0.9 }])
        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:full_active)
      end

      it 'transitions dormant_active -> dormant when dream_complete: true with no signals' do
        client.set_mode(mode: :dormant_active)
        result = client.evaluate_mode_transition(dream_complete: true)
        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:dormant)
        expect(client.tick_status[:last_dream_completed_at]).not_to be_nil
      end

      it 'stays dormant_active when no signals and dream not complete' do
        client.set_mode(mode: :dormant_active)
        result = client.evaluate_mode_transition
        expect(result[:transitioned]).to be false
        expect(result[:current_mode]).to eq(:dormant_active)
      end

      it 'keeps dormant backed off after a completed dream cycle' do
        state = client.send(:tick_state)
        state.record_dream_completed
        allow(state).to receive(:seconds_since_signal).and_return(1801.0)

        result = client.evaluate_mode_transition

        expect(result[:transitioned]).to be false
        expect(result[:current_mode]).to eq(:dormant)
      end

      it 'allows dormant_active again after dream backoff elapses' do
        state = client.send(:tick_state)
        state.record_dream_completed
        allow(state).to receive(:seconds_since_signal).and_return(1801.0)
        allow(state).to receive(:last_dream_receipts).and_return([Time.now.utc - 1801, nil])

        result = client.evaluate_mode_transition

        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:dormant_active)
      end
    end

    context 'sentinel -> dormant_active' do
      it 'transitions sentinel -> dormant_active after SENTINEL_TO_DREAM_THRESHOLD with no signals' do
        client.set_mode(mode: :sentinel)
        state = client.send(:tick_state)
        allow(state).to receive(:seconds_since_signal).and_return(601.0)
        result = client.evaluate_mode_transition
        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:dormant_active)
      end
    end

    context 'full_active cooldown' do
      it 'demotes full_active when there is no recent signal history' do
        client.send(:tick_state).transition_to(new_mode: :full_active)
        action_called = false

        result = client.execute_tick(
          phase_handlers: {
            action_selection: lambda do |**|
              action_called = true
              { status: :ok }
            end
          }
        )

        expect(result[:mode]).to eq(:sentinel)
        expect(result[:phases_executed]).not_to include(:action_selection)
        expect(action_called).to be false
      end

      it 'demotes full_active after ACTIVE_TIMEOUT when only human-direct signal history exists' do
        client.set_mode(mode: :full_active)
        state = client.send(:tick_state)
        allow(state).to receive(:last_high_salience_at).and_return(nil)
        allow(state).to receive(:last_signal_at).and_return(Time.now.utc - 301)
        allow(state).to receive(:seconds_since_signal).and_return(301.0)

        result = client.evaluate_mode_transition

        expect(result[:transitioned]).to be true
        expect(result[:new_mode]).to eq(:sentinel)
      end
    end
  end

  describe '#set_mode' do
    it 'sets valid mode' do
      result = client.set_mode(mode: :full_active)
      expect(result[:mode]).to eq(:full_active)
    end

    it 'rejects an invalid mode without creating an exception or changing state' do
      previous = client.tick_status
      expect(client).not_to receive(:handle_exception)
      result = client.set_mode(mode: :invalid)
      expect(result).to include(success: false, error: :invalid_mode, valid_modes: Legion::Extensions::Tick::Helpers::Constants::MODES)
      expect(client.tick_status).to eq(previous)
    end
  end

  describe '#tick_status' do
    it 'returns current state' do
      status = client.tick_status
      expect(status[:mode]).to eq(:dormant)
      expect(status[:tick_count]).to eq(0)
    end
  end
end
