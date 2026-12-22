# frozen_string_literal: true

RSpec.describe Legion::Extensions::Tick::Helpers::State do
  let(:state) { described_class.new }

  describe '#initialize' do
    it 'starts in dormant mode' do
      expect(state.mode).to eq(:dormant)
    end

    it 'starts with zero tick count' do
      expect(state.tick_count).to eq(0)
    end
  end

  describe '#record_signal' do
    it 'updates last_signal_at' do
      state.record_signal
      expect(state.last_signal_at).not_to be_nil
    end

    it 'updates last_high_salience_at for high salience signals' do
      state.record_signal(salience: 0.8)
      expect(state.last_high_salience_at).not_to be_nil
    end

    it 'does not update last_high_salience_at for low salience' do
      state.record_signal(salience: 0.3)
      expect(state.last_high_salience_at).to be_nil
    end

    it 'reads the same live salience threshold for callers recording individual signals' do
      Legion::Settings.with_overlay({ extensions: { tick: { high_salience_threshold: 0.95 } } }) do
        state.record_signal(salience: 0.9)
        expect(state.last_high_salience_at).to be_nil
        expect(state.last_signal_at).to be_a(Time)
      end
      state.record_signal(salience: 0.9)
      expect(state.last_high_salience_at).to eq(state.last_signal_at)
    end

    it 'rejects invalid salience thresholds before updating the signal history' do
      Legion::Settings.with_overlay({ extensions: { tick: { high_salience_threshold: -0.1 } } }) do
        expect { state.record_signal(salience: 0.8) }.to raise_error(ArgumentError, /high_salience_threshold/)
      end
      expect(state.last_signal_at).to be_nil
      expect(state.last_high_salience_at).to be_nil
    end

    it 'updates last_high_salience_at for human direct signals' do
      state.record_signal(salience: 0.3, source_type: :human_direct)
      expect(state.last_high_salience_at).not_to be_nil
    end
  end

  describe '#increment_tick' do
    it 'increments the tick count' do
      state.increment_tick
      expect(state.tick_count).to eq(1)
    end

    it 'clears phase results' do
      state.record_phase(phase: :test, result: { result: true })
      state.increment_tick
      expect(state.phase_results).to be_empty
    end
  end

  describe '#seconds_since_signal' do
    it 'treats a fresh boot as recently active' do
      expect(state.seconds_since_signal).to eq(0.0)
    end
  end

  describe '#seconds_since_high_salience' do
    it 'treats missing high-salience history as recent, not infinite' do
      expect(state.seconds_since_high_salience).to eq(0.0)
    end
  end

  describe '#record_dream_completed' do
    it 'updates last_dream_completed_at' do
      state.record_dream_completed
      expect(state.last_dream_completed_at).not_to be_nil
    end
  end

  describe '#seconds_since_dream_completed' do
    it 'treats missing dream completion history as eligible for a dream cycle' do
      expect(state.seconds_since_dream_completed).to eq(Float::INFINITY)
    end
  end

  describe '#transition_to' do
    it 'changes mode' do
      state.transition_to(new_mode: :sentinel)
      expect(state.mode).to eq(:sentinel)
    end

    it 'rejects an unknown mode before recording it' do
      expect { state.transition_to(new_mode: :unknown) }.to raise_error(ArgumentError, /tick mode/)
      expect(state.mode).to eq(:dormant)
      expect(state.mode_history.size).to eq(1)
    end

    it 'tracks mode history' do
      state.transition_to(new_mode: :sentinel)
      state.transition_to(new_mode: :full_active)
      expect(state.mode_history.size).to eq(3) # initial + 2 transitions
    end

    it 'keeps the latest 50 entries by default and accepts a larger configured history' do
      52.times { |index| state.transition_to(new_mode: index.even? ? :sentinel : :dormant) }
      expect(state.mode_history.size).to eq(50)
      Legion::Settings.with_overlay({ extensions: { tick: { mode_history_limit: 52 } } }) do
        state.transition_to(new_mode: :sentinel)
        state.transition_to(new_mode: :full_active)
        expect(state.mode_history.size).to eq(52)
      end
    end

    it 'trims all excess entries on the first transition after a limit reduction' do
      state.transition_to(new_mode: :sentinel)
      state.transition_to(new_mode: :full_active)
      Legion::Settings.with_overlay({ extensions: { tick: { mode_history_limit: 1 } } }) do
        state.transition_to(new_mode: :dormant)
      end
      expect(state.mode_history).to contain_exactly(include(mode: :dormant, at: be_a(Time)))
    end

    it 'rejects an invalid retention setting before changing the mode or its history' do
      previous = state.mode_history.dup
      Legion::Settings.with_overlay({ extensions: { tick: { mode_history_limit: false } } }) do
        expect { state.transition_to(new_mode: :sentinel) }.to raise_error(ArgumentError, /mode_history_limit/)
      end
      expect(state.mode).to eq(:dormant)
      expect(state.mode_history).to eq(previous)
    end

    it 'does not add duplicate entries for same mode' do
      state.transition_to(new_mode: :dormant) # already dormant
      expect(state.mode_history.size).to eq(1)
    end
  end

  describe '#to_h' do
    it 'returns state as hash' do
      h = state.to_h
      expect(h).to have_key(:mode)
      expect(h).to have_key(:tick_count)
      expect(h).to have_key(:last_dream_completed_at)
      expect(h).to have_key(:phases_completed)
    end
  end
end
