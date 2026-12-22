# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Orchestrator OpenInference instrumentation' do
  let(:host) { Object.new.extend(Legion::Extensions::Tick::Runners::Orchestrator) }

  before do
    stub_const('Legion::Telemetry::OpenInference', Module.new do
      def self.open_inference_enabled?
        true
      end

      def self.agent_span(**)
        yield(nil)
      end
    end)
  end

  describe '#execute_tick' do
    it 'wraps tick execution in agent_span' do
      expect(Legion::Telemetry::OpenInference).to receive(:agent_span)
        .with(hash_including(name: kind_of(String), mode: kind_of(Symbol)))
        .and_yield(nil)

      host.execute_tick(signals: [], phase_handlers: {})
    end

    it 'works without OpenInference loaded' do
      hide_const('Legion::Telemetry::OpenInference')
      result = host.execute_tick(signals: [], phase_handlers: {})
      expect(result[:tick_number]).to eq(1)
    end

    it 'supplies the correct default budget for each scheduled mode' do
      { dormant: 200, sentinel: 500, full_active: 5000, dormant_active: 5000 }.each do |mode, milliseconds|
        expect(Legion::Telemetry::OpenInference).to receive(:agent_span)
          .with(hash_including(mode: mode, budget_ms: milliseconds)).once.and_yield(nil)
        host.set_mode(mode: mode)
        host.execute_tick
      end
    end

    it 'measures the actual promoted schedule without exposing the human correlation to telemetry' do
      expect(Legion::Telemetry::OpenInference).to receive(:agent_span)
        .with(name: 'tick-1', mode: :full_active, phase_count: 18, budget_ms: 5000).and_yield(nil)

      host.execute_tick(signals: [{ source_type: :human_direct }], identity: 'private',
                        enabled_optional_phases: %i[metacognition global_workspace])
    end
  end
end
