# lex-tick

Atomic cognitive processing cycle for brain-modeled agentic AI. Implements 16 default active phases, 4 operating modes, mode transitions, and explicitly enabled optional work.

## Hosted heartbeat

Tick schedules bounded phase handlers. Registering a handler by itself does not schedule its phase.

LegionIO starts one `Every` actor, `Tick::Actor::Tick`. Its matching runner executes
`heartbeat`. A running GAIA drains input and reports whether an idle tick has due work.
Otherwise Tick can run the standalone orchestrator. Cortex disables the timer when it owns scheduling.

For a due step, Tick uses `Legion::Dispatch.submit` to call `Legion::Ingress.run` on the same node.
The target is `Legion::Extensions::Agentic::Executive::Runners::Goals.advance`.
The job receives the tick number, the agent start time and a preparation-only flag.
The heartbeat returns `queued` when Dispatch accepts the submission. Executive returns the
actual result through Runner, which owns task creation, status reporting and relationship checks.
Ticks with no due work create no Executive job. The trigger has no HTTP route, subscription or model tool.

The actor owns cadence, startup and cancellation. A queued callback checks whether
the actor is still active. An invalid mode returns `success: false` and `:invalid_mode`
without changing the current mode. Execution failures go to `handle_exception` with
the tick number and mode, then propagate with their original backtrace.

### Timer settings

Intervals use seconds. Reload the host to apply a new cadence.

| Setting | Default | Effect |
| --- | ---: | --- |
| `gaia.heartbeat_interval` | 1 | Cadence of a running agent. |
| `extensions.tick.heartbeat_interval` | 1 | Standalone cadence. |
| `extensions.tick.jitter_enabled` | true | Allow a deterministic initial heartbeat delay. |

## Operating Modes

The agent operates in one of four modes at any time:

| Mode | Description | Phases Run | Tick Budget |
|------|-------------|------------|-------------|
| `dormant` | No active signals | `memory_consolidation` only | 0.2s |
| `dormant_active` | Dream cycle — idle consolidation | 10 dream phases, then backoff | 5.0s |
| `sentinel` | Low-activity monitoring | 5 phases | 0.5s |
| `full_active` | Full cognitive engagement | All 16 phases | 5.0s |

Signal salience and time since the last signal determine the active mode.

- A direct human signal or a signal with salience of at least 0.7 promotes a dormant, dreaming or sentinel agent to `full_active` on that tick.
- A quieter non-human signal wakes a dormant agent into `sentinel`.
- An active agent stays active for 300 seconds after the latest direct or high-salience signal. An empty tick during this interval keeps the existing mode.
- A sentinel can dream after 600 seconds of inactivity and becomes dormant after 3,600 seconds.
- A dormant agent can dream after 1,800 seconds of inactivity. A finished or deferred dream returns the agent to dormant and starts the backoff interval.
- Emergency triggers `:firmware_violation` and `:extinction_protocol` promote the agent immediately.

## 16 Active Phases (full_active)

1. `sensory_processing` (12% budget)
2. `emotional_evaluation` (8%)
3. `memory_retrieval` (12%)
4. `knowledge_retrieval` (5%)
5. `identity_entropy_check` (4%)
6. `working_memory_integration` (5%)
7. `procedural_check` (8%)
8. `prediction_engine` (12%)
9. `mesh_interface` (4%)
10. `social_cognition` (4%)
11. `theory_of_mind` (4%)
12. `gut_instinct` (4%)
13. `action_selection` (4%)
14. `memory_consolidation` (4%)
15. `homeostasis_regulation` (5%)
16. `post_tick_reflection` (5%)

Phase percentages are informational. The scheduler checks the monotonic clock
before starting each phase. A running handler can finish even if it exceeds
the budget. The first direct human interaction gets the 16-phase, five-second
active schedule. Optional work shares that budget and is disabled by default.

## 10 Dream Phases (dormant_active)

1. `memory_audit`
2. `association_walk`
3. `contradiction_resolution`
4. `identity_entropy_check`
5. `agenda_formation`
6. `consolidation_commit`
7. `knowledge_promotion`
8. `dream_reflection`
9. `partner_reflection`
10. `dream_narration`

## Optional phases

Version 0.1.18 adds `execute_tick(enabled_optional_phases: [])`. Existing callers
retain exactly their existing schedules, even if they supply additional handlers.
Only these opt-ins are supported:

| Phase | Mode and placement | Required preceding result |
|---|---|---|
| `global_workspace` | `full_active`, after gut instinct and before action selection | Meaningful, successful sensory processing |
| `metacognition` | `full_active`, after post-tick reflection | Meaningful, successful reflection |

```ruby
result = client.execute_tick(
  signals: signals,
  phase_handlers: handlers,
  enabled_optional_phases: %i[global_workspace metacognition]
)
```

Unknown names or a non-array opt-in raise `ArgumentError` before tick state
advances. Repeated names run once. An opt-in does not override the operating
mode. Missing optional handlers return `status: :unavailable`. Failed, missing,
or deferred prerequisite results return `status: :deferred` without invoking
the dependent handler. The caller must submit real candidates to the same workspace that competes, consume its result,
and do not supply fabricated claim, belief, or intention IDs.

`phases_scheduled` is the selected schedule, `phases_executed` contains the
visited phases (including unavailable/no-handler results), and `phases_skipped`
contains phases not visited because the shared tick budget expired. Inspect each
phase's result status rather than treating a visited phase as completed work.

These GAIA mappings have separate triggers.

| Mapping | Activation owner / reason |
|---|---|
| `curiosity_execution` | Explicit background inquiry; performs LLM calls and knowledge writes |
| `dream_cycle` | Existing imagination dream actor; do not duplicate its maintenance cycle |
| `creativity_tick` | Background idea maintenance; no verified tick consumer |
| `lucid_dream` | Request/event supplying a real theme and content |
| `epistemic_vigilance` | Claim submission/review with a real source and claim ID |
| `predictive_processing` | Prediction/outcome event pair with a meaningful domain and consumer |
| `free_energy` | Belief observation event; stale-state maintenance remains actor-owned |
| `default_mode_network` | Existing idle-aware background lifecycle, not unconditional thought generation |
| `prospective_memory` | Intention lifecycle events; monitoring is not task execution |
| `inner_speech` | Meaningful narration event; decay remains actor-owned |

Consumers must require 0.1.18 or verify the explicit keyword before opting in.
Older versions accept arbitrary context keywords and would silently ignore it.

## Installation

Add to your Gemfile:

```ruby
gem 'lex-tick'
```

## Usage

```ruby
require 'legion/extensions/tick/client'

client = Legion::Extensions::Tick::Client.new

# Execute a tick with signals and phase handlers
result = client.execute_tick(
  signals: [{ salience: 0.8, source_type: :human_direct, content: "Hello" }],
  phase_handlers: {
    sensory_processing: ->(state:, signals:, prior_results:, **) {
      { processed: signals.size }
    },
    action_selection: ->(state:, signals:, prior_results:, **) {
      { action: :respond }
    }
  }
)

# Result shape
result[:mode]            # => :full_active
result[:tick_number]     # => 1
result[:phases_executed] # => [:sensory_processing, ..., :post_tick_reflection]
result[:elapsed]         # => 0.001

# Check/set mode
client.tick_status
client.set_mode(mode: :sentinel)
# set_mode is sticky for one tick — automatic mode evaluation is skipped on the next execute_tick call

# Force mode transition for emergency
client.evaluate_mode_transition(
  emergency: :firmware_violation
)
```

The result preserves supplied `identity`, `conversation_id` and `exchange_id`.
Other caller context is passed only to the handlers.

## State Object

The `Legion::Extensions::Tick::Helpers::State` object persists across ticks and tracks:

- `mode` - current operating mode
- `tick_count` - total ticks executed
- `last_signal_at` / `last_high_salience_at` - timestamps driving mode decay
- `last_dream_completed_at` - most recent fully successful dream cycle
- `last_dream_deferred_at` - most recent incomplete, failed, unhandled, or interrupted dream; both timestamps enforce dream backoff
- `phase_results` - results from the current tick's phases
- `mode_history` - last 50 mode transitions with timestamps

## Development

The standalone client and this gem's test suite run without installing the LegionIO
host. In a running service, extension discovery supplies the actor base, runner
helpers and definition DSL. The service owns Dispatch and Ingress. Unit tests
exercise Tick with doubles at those boundaries, including delayed startup,
cancellation, queue rejection and the arguments sent to Executive.

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

## License

MIT
