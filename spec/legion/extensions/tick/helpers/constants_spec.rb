# frozen_string_literal: true

RSpec.describe Legion::Extensions::Tick::Helpers::Constants do
  describe '.phases_for_mode' do
    it 'returns 1 phase for dormant' do
      phases = described_class.phases_for_mode(mode: :dormant)
      expect(phases).to eq([:memory_consolidation])
    end

    it 'returns 5 phases for sentinel' do
      phases = described_class.phases_for_mode(mode: :sentinel)
      expect(phases.size).to eq(5)
      expect(phases).to include(:sensory_processing, :memory_retrieval)
    end

    it 'returns all 16 phases for full_active' do
      phases = described_class.phases_for_mode(mode: :full_active)
      expect(phases.size).to eq(16)
    end

    it 'inserts only explicit options at their dependency boundaries without changing the default schedule' do
      selected = described_class.phases_for_mode(mode: :full_active, enabled_optional_phases: %i[metacognition global_workspace], trace: true)
      expect(selected[selected.index(:gut_instinct), 3]).to eq(%i[gut_instinct global_workspace action_selection])
      expect(selected.last(2)).to eq(%i[post_tick_reflection metacognition])
      expect(described_class.phases_for_mode(mode: :full_active).size).to eq(16)
    end
  end

  describe '.tick_budget' do
    it 'returns 0.2s for dormant' do
      expect(described_class.tick_budget(mode: :dormant)).to eq(0.2)
    end

    it 'returns 0.5s for sentinel' do
      expect(described_class.tick_budget(mode: :sentinel)).to eq(0.5)
    end

    it 'returns 5.0s for full_active' do
      expect(described_class.tick_budget(mode: :full_active)).to eq(5.0)
    end
  end

  it 'defines exactly 16 phases' do
    expect(Legion::Extensions::Tick::Helpers::Constants::PHASES.size).to eq(16)
  end

  it 'defines phase budgets for all active phases' do
    Legion::Extensions::Tick::Helpers::Constants::PHASES.each do |phase|
      expect(Legion::Extensions::Tick::Helpers::Constants::PHASE_BUDGETS).to have_key(phase)
    end
  end

  describe 'MODES' do
    it 'includes dormant_active' do
      expect(Legion::Extensions::Tick::Helpers::Constants::MODES).to include(:dormant_active)
    end

    it 'has exactly 4 modes' do
      expect(Legion::Extensions::Tick::Helpers::Constants::MODES.size).to eq(4)
    end
  end

  describe 'DREAM_PHASES' do
    it 'defines 10 dream phases' do
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.size).to eq(10)
    end

    it 'includes partner_reflection' do
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES).to include(:partner_reflection)
    end

    it 'has partner_reflection between dream_reflection and dream_narration' do
      idx_reflection = Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.index(:dream_reflection)
      idx_partner    = Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.index(:partner_reflection)
      idx_narration  = Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES.index(:dream_narration)
      expect(idx_partner).to be > idx_reflection
      expect(idx_partner).to be < idx_narration
    end

    it 'lists all phases in order' do
      expected = %i[
        memory_audit association_walk contradiction_resolution
        identity_entropy_check agenda_formation consolidation_commit
        knowledge_promotion dream_reflection partner_reflection dream_narration
      ]
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES).to eq(expected)
    end
  end

  describe 'MODE_PHASES' do
    it 'maps dormant_active to the 10 dream phases' do
      expect(Legion::Extensions::Tick::Helpers::Constants::MODE_PHASES[:dormant_active]).to eq(Legion::Extensions::Tick::Helpers::Constants::DREAM_PHASES)
    end
  end

  describe '.tick_budget' do
    it 'returns DREAM_TICK_BUDGET for dormant_active' do
      expect(described_class.tick_budget(mode: :dormant_active)).to eq(Legion::Extensions::Tick::Helpers::Constants::DREAM_TICK_BUDGET)
    end
  end

  describe 'dream thresholds' do
    it 'defines DREAM_IDLE_THRESHOLD as 1800' do
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_IDLE_THRESHOLD).to eq(1800)
    end

    it 'defines SENTINEL_TO_DREAM_THRESHOLD as 600' do
      expect(Legion::Extensions::Tick::Helpers::Constants::SENTINEL_TO_DREAM_THRESHOLD).to eq(600)
    end

    it 'defines DREAM_BACKOFF_INTERVAL as 1800' do
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_BACKOFF_INTERVAL).to eq(1800)
    end

    it 'defines DREAM_TICK_BUDGET as finite' do
      expect(Legion::Extensions::Tick::Helpers::Constants::DREAM_TICK_BUDGET).to eq(5.0)
    end
  end
end
