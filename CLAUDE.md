# lex-tick

`Legion::Extensions::Tick` selects a mode, schedules its phases and checks
the elapsed time before each phase. The host supplies the handlers. Work
already running may finish after the budget expires.

## Modes and defaults

| Mode | Budget | Schedule |
| --- | ---: | --- |
| `dormant` | 0.2 s | Memory consolidation |
| `dormant_active` | 5 s | Ten dream phases, then backoff |
| `sentinel` | 0.5 s | Five monitoring phases |
| `full_active` | 5 s | Sixteen active phases plus explicit opt-ins |

The [phase lists](lib/legion/extensions/tick/helpers/constants.rb) define
the order. Global workspace and metacognition require explicit opt-in and
successful prerequisites. They share the active budget.

Read [settings.rb](lib/legion/extensions/tick/settings.rb) for the
`extensions.tick` defaults. Keep these transitions consistent with
`idle_transition` and `execute_tick`.

- Direct human or high-salience input promotes immediately to `full_active`.
  The default threshold is 0.7. Quieter input wakes a dormant host to `sentinel`.
- The active cooldown lasts 300 seconds by default. A sentinel can dream after
  600 idle seconds or become dormant after 3,600 seconds. Dormancy takes priority.
- A dormant host can dream after 1,800 idle seconds. The default completed
  backoff is 1,800 seconds. Deferred reviews retry in 300 seconds unless a
  newer signal starts a new idle window.
- Emergency promotion bypasses ordinary timing. `set_mode` overrides one tick.

## Host integration

The single heartbeat timer targets `Legion::Extensions::Tick::Runners::Tick.heartbeat`.
The host owns Dispatch and Ingress. Tick submits one due Executive goal or
one Language review locally. A manual GAIA review follows the same timing
and Language dispatch rules. It never forces a mode or drains input.

Use an individual host or `Legion::Extensions::Tick::Client` for each owner.
Only `idle_clock` is suitable for restart. Restore it once on a fresh client
before any tick. The host verifies ownership and manages storage. Never
save phase results, signals or a forced mode as timing state.

The [README](README.md) covers setup, optional phases, dispatch and verification.
