# lex-tick

Atomic cognitive processing cycle for brain-modeled agentic AI. Implements 16 default active phases, 4 operating modes, mode transitions, and explicitly enabled optional work.

## Hosted heartbeat

Tick schedules bounded phase handlers. Registering a handler by itself does not schedule its phase.

LegionIO starts one `Every` actor, `Legion::Extensions::Tick::Actor::Tick`. Its matching runner executes
`heartbeat`. GAIA binds its in-process heartbeat at startup and removes it at shutdown.
GAIA 0.10.0 can still drain signals through its older heartbeat before the host adopts
registration. Revoking a binding disables that fallback. An unbound current host uses
the standalone orchestrator.

If another tick is already running, the heartbeat returns
`{ success: true, status: 'task.skipped', reason: :in_flight }`.
The overlapping call runs no phases and submits no job.

During shutdown or reload, the timer stops entering Runner when the host sets
`client.shutting_down` to `true`. A heartbeat already admitted keeps its dispatch
receipt. If GAIA detaches or returns `:not_started` or `:stale_heartbeat` during
shutdown before a handoff, Tick reports `task.skipped` with reason
`:shutting_down`. Outside shutdown those errors remain failures.
The standalone heartbeat needs no shutdown setting.

For a due step, Tick uses `Legion::Dispatch.submit` to call `Legion::Ingress.run` on the same node.
Executive's `Goals.advance` receives an operation ID, the tick number, the agent start time and
a preparation-only flag. Language's `Dream.review` receives only an operation ID and cannot
chain a subtask. The heartbeat returns `queued` after Dispatch accepts a submission.
Runner owns task creation and reports the result. A replaced host invalidates queued work.
Ticks with no due work create no task. The trigger has no HTTP route, subscription or model tool.

For goal work, Tick sends the installation’s optional `data.tenant_id` as top-level task metadata alongside
the Executive arguments. The reference engine forwards the key into Runner options but does not persist it
to `tasks.tenant_id`; coordinated core #265 adds that engine-side insert, so Tasker continuations and
tenant-scoped Synapse reviews of these goals depend on that follow-up. An unconfigured installation omits
the tenant. A configured tenant must be a nonempty string. Caller-supplied tenant fields cannot select another
scope. If the host changes tenant before pickup, Tick releases the pending operation without dispatching it
under the new tenant. Dream submissions are unchanged.

Hosts install a fresh callable per boot with
`Legion::Extensions::Tick::Helpers::Heartbeat.bind!(operation: callback)`.
On shutdown, call `Legion::Extensions::Tick::Helpers::Heartbeat.unbind!(operation: callback)`
with that boot's callable. A delayed shutdown leaves a replacement host attached.
Pending jobs verify the original registration again before entering Ingress.
An authenticated owner can ask GAIA to review the selected project through
`POST /api/gaia/dream`. GAIA checks the same idle clock, live grants and pending
work as the timer. A due request uses Tick's existing local Language handoff.
An early request reports the reason and next eligible time. It cannot force a
mode, drain input or read a journal. `GET /api/gaia/mind` reports the outcome
under `activity.dream`.

On an empty heartbeat, GAIA can call `idle_transition` on each person's Tick client.
The result reports `due` and the target `mode` using the same cooldown and dream
backoff windows as `execute_tick`. Checking leaves the current mode, tick count,
and any one-cycle override intact.

### Following a heartbeat

At debug level, every executed tick reports its schedule, phase starts, durations,
outcomes and missing prerequisites, including empty ticks. Tick also reports worker
pickup delay and discarded work after a host change. Message blocks are evaluated
only when debug logging is enabled.
An `idle_transition` message identifies the due mode and whether a threshold,
one-tick override or active dream made it due. The check leaves the mode and
tick number unchanged. A restored clock reports its mode without its timestamps.
An explicit `tick_status` query emits one debug entry with the mode, tick
number and phase count. Signal times and phase results stay out of the entry.
Recurring schedule summaries stay at debug. Info records timer lifecycle, mode changes,
dream outcomes and accepted work. `action=submit` with `status=queued` records Dispatch acceptance.
The runner reports task completion. A scoped review gets `action=acknowledge`
with `status=completed` only after the host accepts the journal.
Warnings identify refused handoffs, blocked Ingress,
failed phases, rejected writes and exhausted budgets. Check `next_phase` and
`skipped` to distinguish an overrun in the final phase from work left unvisited.
Execution exceptions use the native `handle_exception` at error level and propagate
with their original backtrace. Failures remain visible at warn or error even on an otherwise quiet timer.
Use the framework's `logging.level` setting to select verbosity. Tick uses the
native component logger; hosted clients retain their host's logger configuration.

A host-returned error adds its code to the warning, such as
`action=heartbeat status=failed reason=host_error error=contained`.
The runner keeps that code as its failed `status`; private host context stays out of the warning.

The schedule summary counts `visited` and `unvisited` phases. A visited handler
can return a skip. A deferred unscoped dream groups incomplete phases by
outcome, including `skipped`, `deferred`, `unavailable`, `no_handler`,
`no_result`, `partial` and `budget_skipped`. The `failed` group identifies
actual failures, errors and timeouts. Empty groups are omitted. A dream
with no usable material stays on the configured retry interval.

### Confirming a scoped dream

Tick returns the scheduled mode in `scheduled_mode` and the final mode in `mode`.
A scoped dream returns to dormant and starts deferred backoff immediately.
When the host defers narration to Language, `host.awaiting_dream?(tick_number:)`
lets it recheck the pending review before appending the journal.
After the host rechecks the owner, scope and current evidence and stores the journal entry, call
`host.acknowledge_dream!(tick_number: result.fetch(:tick_number))`
on the same dedicated host. A successful acknowledgment credits that review once.
For durable storage, supply a block to `acknowledge_dream!`. It receives the frozen
clock that would follow a successful write. Return `true` only after the review,
clock and any authorized work have committed together. A rejection or exception
keeps deferred backoff. The block may inspect the host but must leave tick and
mode changes to the scheduler.
Use one scheduler per client. The scheduler can accept a new signal while journal
storage runs. Each receipt admits one writer. A late success credits its own
review and preserves newer activity, deferrals and completions. The storage
owner must check the live scope and revision before writing the projected clock.
Missing observations, delegated maintenance and private promotion exclusions keep
their own phase statuses. A stale review returns `success: false` and
`status: :stale_dream` from the heartbeat.

A failed or budget-skipped narration stays deferred. A new tick or mode change
invalidates the pending acknowledgment. It never enters the idle clock, task
catalog, HTTP routes or model tools. Standalone dreams still require all scheduled
phases to complete.

The actor owns cadence, startup and cancellation. A queued callback checks whether
the actor is still active. An invalid mode returns `success: false` and `:invalid_mode`
without changing the current mode. Execution failures go to `handle_exception` with
the tick number and mode, then propagate with their original backtrace.

### Restoring idle timing

Use `idle_clock` on a dedicated client or GAIA host after a tick. It returns
`nil` before the first signal, during a dream or while a forced mode is pending.
A saved clock contains the mode string and four Unix timestamps in integer
microseconds. `last_signal_at` is required. `last_high_salience_at`,
`last_dream_completed_at` and `last_dream_deferred_at` may be `nil`.

```ruby
require 'legion/extensions/tick/client'
require 'legion/json'

client = Legion::Extensions::Tick::Client.new
client.execute_tick(signals: [{ source_type: :human_direct }])
saved = Legion::JSON.dump(client.idle_clock)

restarted = Legion::Extensions::Tick::Client.new
restored = restarted.restore_idle_clock(clock: Legion::JSON.load(saved))
restarted.idle_transition if restored[:success]
```

The caller stores the clock under the verified agent and identity and supplies
only that owner's record. Tick stores no transcript, identity or phase results
in the clock. These two local helpers are outside the job catalog.
Restoration accepts a fresh dormant host once. Invalid input returns
`reason: :invalid_clock`, and an occupied or forced host returns
`reason: :already_active`. Both return `success: false` and leave state intact.
A successful restore starts with zero ticks and applies the current operating
settings on the next transition.

To inspect a saved clock before restoring it, call
`Legion::Extensions::Tick::Helpers::Timing.next_dream_at(clock:, timing: Legion::Settings[:extensions][:tick])`.
This returns the earliest eligible UTC time, or `nil` for a missing or invalid
clock or disabled Tick. It leaves the clock alone. The next heartbeat still
applies any intervening mode transition and checks current policy.

### Timer settings

`extensions.tick` is the Legion Settings namespace for the timer, mode timeouts,
dream backoffs, salience threshold, retained history and per-mode budgets below.
GAIA hosts and standalone clients read the same Tick settings. Saved idle-clock
timestamps are runtime state; they do not replace the configured policy.

For example, this Legion Settings fragment changes cadence, deferred retry and the
sentinel budget while preserving defaults for omitted keys:

```json
{
  "extensions": {
    "tick": {
      "heartbeat_interval": 2,
      "dream_retry_interval": 120,
      "tick_budgets": { "sentinel": 0.25 }
    }
  }
}
```

Intervals use seconds. The actor reads cadence and initial jitter at startup.
Reload the host to apply changes to those settings. Move any custom GAIA heartbeat
interval to `extensions.tick.heartbeat_interval`. The same timer serves both
running agents and standalone orchestration.

| Setting | Default | Effect |
| --- | ---: | --- |
| `extensions.tick.enabled` | true | Allow Tick to start its timer. Each callback also checks this flag. |
| `extensions.tick.heartbeat_interval` | 1 | Positive, finite cadence in seconds, including fractional values. |
| `extensions.tick.jitter_enabled` | true | Allow a deterministic initial heartbeat delay. |
| `extensions.tick.jitter_ratio` | 0.1 | Fraction of the interval used to bound the initial delay, from 0 to 1. |
| `extensions.tick.jitter_cap` | 900 | Maximum delay window, an integer from 1 to 900 seconds. |

Set `enabled` to `false` to pause an existing timer's work. Setting it back to
`true` lets that timer resume. A disabled extension at startup has no timer,
and a cancelled timer stays stopped. Both cases require a host reload to start
a new timer.

Tick computes a stable whole-second offset below the smaller of the fractional
window and the cap. A window under one second gives zero delay. Invalid intervals
and non-boolean jitter switches raise `ArgumentError` before scheduling. Tick
also checks the ratio and cap when jitter is enabled.

### Live operating settings

Set any subset of the following keys under `extensions.tick`. Tick registers
defaults with the settings loader when the extension or client loads. Each
automatic tick validates the current settings before updating its counter or
timestamps. Changes apply on the next tick, including for a standalone client.
Direct calls to `evaluate_mode_transition` also use the current settings. Emergency
promotion bypasses the ordinary timing policy.

| Key | Default | Meaning |
| --- | ---: | --- |
| `active_timeout` | 300 | Seconds without a direct or high-salience signal before leaving full activity. |
| `sentinel_timeout` | 3600 | Seconds idle before a sentinel becomes dormant. This takes priority over dreaming. |
| `sentinel_to_dream_threshold` | 600 | Seconds idle before a sentinel can dream. |
| `dream_idle_threshold` | 1800 | Seconds idle before a dormant agent can dream. |
| `dream_backoff_interval` | 1800 | Seconds to wait after a completed dream. |
| `dream_retry_interval` | 300 | Seconds to wait after a deferred, interrupted or budget-skipped dream. |
| `high_salience_threshold` | 0.7 | Minimum salience for immediate activation, from 0 to 1. A direct human turn always qualifies. |
| `mode_history_limit` | 50 | Positive integer count of recent mode entries to retain. Lowering the limit trims excess entries on the next mode change. |

All six time windows require positive finite numbers. The salience threshold
must be finite. Use `extensions.tick.tick_budgets` to reduce the time available
to individual modes. The following defaults are also their hard ceilings.

```json
{
  "dormant": 0.2,
  "dormant_active": 5.0,
  "sentinel": 0.5,
  "full_active": 5.0
}
```

Mode budgets require positive finite seconds. Omitted modes retain their own
defaults. Unknown modes and invalid values raise `ArgumentError` before the tick
starts, preserving any one-cycle override. Handler context cannot override the
schedule or its budget.

## Operating Modes

The agent operates in one of four modes at any time:

| Mode | Description | Phases Run | Tick Budget |
|------|-------------|------------|-------------|
| `dormant` | No active signals | `memory_consolidation` only | 0.2s |
| `dormant_active` | Dream cycle — idle consolidation | 10 dream phases, then backoff | 5.0s |
| `sentinel` | Low-activity monitoring | 5 phases | 0.5s |
| `full_active` | Full cognitive engagement | All 16 phases | 5.0s |

Signal salience and time since the last signal determine the active mode. These examples use the defaults.

- A direct human signal or a signal with salience of at least 0.7 promotes a dormant, dreaming or sentinel agent to `full_active` on that tick.
- A quieter non-human signal wakes a dormant agent into `sentinel`.
- An active agent stays active for 300 seconds after the latest direct or high-salience signal. An empty tick during this interval keeps the existing mode.
- A sentinel can dream after 600 seconds of inactivity and becomes dormant after 3,600 seconds.
- A dormant agent can dream after 1,800 seconds of inactivity. After a deferral it can retry in 300 seconds without a fresh signal or another idle window. A new signal supersedes that retry. A completed dream always retains its own 1,800-second backoff.
- Emergency triggers `:firmware_violation` and `:extinction_protocol` promote the agent immediately.

## 16 Active Phases (full_active)

1. `sensory_processing`
2. `emotional_evaluation`
3. `memory_retrieval`
4. `knowledge_retrieval`
5. `identity_entropy_check`
6. `working_memory_integration`
7. `procedural_check`
8. `prediction_engine`
9. `mesh_interface`
10. `social_cognition`
11. `theory_of_mind`
12. `gut_instinct`
13. `action_selection`
14. `memory_consolidation`
15. `homeostasis_regulation`
16. `post_tick_reflection`

All phases share the mode's time budget. The scheduler checks the monotonic
clock before starting each phase. A running handler can finish even if it exceeds
the budget. By default, the first direct human interaction gets the 16-phase, five-second
active schedule. Optional work shares that budget and is disabled by default.
Regulation receives elapsed time and the active budget in seconds. The final
result includes `elapsed` and `budget` even when regulation was skipped.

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

Each runner reports `success`. For a successful tick, inspect the individual
phase results to find deferred or incomplete work. The result preserves any
supplied `identity`, `conversation_id` and `exchange_id`. Other caller context
reaches only the handlers. Tick supplies each handler's state and prior results.

## State Object

The `Legion::Extensions::Tick::Helpers::State` object persists across ticks and tracks:

- `mode` - current operating mode
- `tick_count` - total ticks executed
- `last_signal_at` / `last_high_salience_at` - timestamps driving mode decay
- `last_dream_completed_at` - most recent successful standalone cycle or acknowledged scoped journal
- `last_dream_deferred_at` - most recent incomplete, failed, unhandled or interrupted dream. The existing five-field clock retains both timestamps for restart.
- `phase_results` - results from the current tick's phases
- `mode_history` - timestamped mode changes and the initial mode, retaining the latest 50 entries by default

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
