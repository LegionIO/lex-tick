# Changelog

## [0.1.25] - 2026-12-31
### Fixed
- Remove the obsolete timer suppression for the retired scheduler.
- Restore debug schedule and phase traces on empty ticks, and keep recurring schedule summaries at debug instead of info. Preserve actionable warnings and native exception reporting.

## [0.1.24] - 2026-12-30
### Fixed
- Include the returned host error code in failed heartbeat warnings without copying private host context or changing the failed runner result.

## [0.1.23] - 2026-12-26
### Changed
- Replace the positional heartbeat registration setter with `bind!(operation:)`, require `operation_id:` at submission, and mark the public journal operation as `acknowledge_dream!`.

### Fixed
- Evaluate dream retry and completion backoffs from one receipt snapshot so a concurrent journal commit cannot make a dream due before either window elapses.
- Report overlapping heartbeats with canonical `task.skipped` status through Runner and accept both symbol and wire-string status forms in the heartbeat definition.
- Project a dream deadline only when `extensions.tick.enabled` is exactly `true`; pass the principal directly to Ingress.


## [0.1.22] - 2026-12-22
### Fixed
- Carry the host’s optional `data.tenant_id` as top-level metadata on tracked Executive goal submissions. The reference engine forwards the key into Runner options but does not persist it to `tasks.tenant_id`; Tasker continuation and tenant-scoped Synapse review depend on the engine-side insert (coordinated core #265). Reject invalid names and release queued goals when the scope changes. Keep unscoped and dream payloads unchanged.
- Stop admitting timer callbacks while the host shuts down. If GAIA detaches during a heartbeat, preserve its dispatch receipt or report `task.skipped`. Keep standalone execution and normal host errors unchanged outside shutdown.
- Distinguish skipped, unavailable, deferred and unvisited dream phases from failures in Tick logs. Preserve the returned phases, journal acknowledgment and retry clock. Warn when a handler returns an error alongside a skip.
- Report overlapping heartbeats as skipped without crediting another tick or submitting a job.
- Keep the heartbeat responsive during journal storage. A completed write credits only its own review and preserves newer signals, retries and completions.
- Revoke a departing host's heartbeat with `unbind!(operation:)`. Queued jobs check the original registration even when another boot reuses its callback. A worker that finishes or raises during submission releases its handoff once.
- Let a dedicated host credit a scoped dream once, after the host rechecks its owner and records the journal. Skipped observations and delegated maintenance keep their own phase outcomes. Stale reviews, failed narration and missing acknowledgments retain deferred backoff.
- Report a stale dream without exposing private context. Invalidate queued work when its host binding changes.
- Keep the GAIA 0.10.0 heartbeat working during upgrades. A revoked binding cannot fall back to an older host.
- Let a host commit the projected idle clock together with the journal receipt. Rejecting or interrupting that write leaves the dream deferred. Concurrent acknowledgments cannot repeat the write.

### Changed
- Bind the heartbeat at host startup and submit at most one local Executive or Language job per heartbeat. Language receives only an operation ID. A deferred narration earns completion only after the current journal is recorded.
- Use the same registered local dispatch path for owner-requested and scheduled reviews. A replaced or revoked binding cannot submit a task.

### Added
- Log the mode, tick number and phase count on explicit status queries. The heartbeat and unchanged idle checks stay quiet.
- Report restored idle clocks and explain each due mode check before execution. Leave unchanged idle polls and already active clocks quiet.
- Trace active phases, deadlines and local job handoffs with native logging. Distinguish stale host bindings and rejected journals from a confirmed review while keeping idle ticks quiet.
- Configure `extensions.tick.dream_retry_interval` independently of completed dream backoff. Deferred work retries after 300 seconds by default on an already idle clock. New activity supersedes the retry, and older saved clocks need no migration.
- Return `scheduled_mode` alongside the final `mode` so callers can distinguish a completed or deferred dream schedule from a dormant maintenance tick.
- Project the next eligible dream time from a saved clock and live settings without restoring or advancing the clock.
- Pass measured elapsed seconds and the current budget to regulation. Include the budget in the final result even when a phase overruns it.

## [0.1.21] - 2026-12-18
### Added
- Export a minimal idle clock from a dedicated Tick client or GAIA host. Restore a validated clock once on a fresh host so active cooldown and dream backoff survive a restart without replaying signals, phase results or forced modes.

### Changed
- Check `extensions.tick.enabled` before each heartbeat. Disabling a running timer skips queued callbacks until re-enabled. A cancelled timer stays stopped.
- Expose a read-only idle transition check so a host can service individual dream cycles on the existing timer.
- Configure retained mode changes with `extensions.tick.mode_history_limit`, defaulting to 50 entries. Remove unused per-phase allocations and the unused emergency latency estimate.
- Read live mode timeouts, dream idle and backoff windows, salience threshold and per-mode tick budgets from `extensions.tick`. Validate one snapshot before changing state and retain the existing mode budgets as hard ceilings.
- Use `extensions.tick.heartbeat_interval` for both standalone and GAIA heartbeats. Move existing agent cadence overrides to this key. Reject invalid intervals and jitter switches before scheduling.
- Register Tick defaults once so partial overrides, scoped settings and reloads work for standalone clients and GAIA. Preserve deterministic jitter and the 900-second ceiling.
- Declare local runner inputs and outputs, return an explicit success flag and keep exposure settings out of the job catalog. Report pending idle demotion even when an active client has no signal history.
- Keep cadence and cancellation on the heartbeat actor. Exclude only the heartbeat from route generation.
- Return invalid modes as validation failures. Report the original execution exception with its tick and mode, then propagate it after dream cleanup.
- Use one heartbeat actor and submit due goal steps to Executive through the host dispatcher and Ingress.
- Remove the second timer, local registration, receipt queue and custom exception handling.
- Keep the standalone bundle independent of the host gem and exercise the timer and job handoff against test doubles.

## [0.1.20] - 2026-12-18
### Added
- Run one coalesced executive wake on a separate local timer. The runner requires the current registration capability and has no HTTP route, MCP tool, or subscription.
- Preserve the sole heartbeat while a private operation is busy. Closing or replacing a registration invalidates its worker.

### Changed
- Honor the registered GAIA heartbeat interval and pass `scheduled: true` to registered agents. Standalone ticks and synchronous legacy agents retain their own dispatch paths.
- Configure standalone heartbeat and worker cadence under `extensions.tick`. Move `tick.jitter_enabled` to `extensions.tick.jitter_enabled`. Every now manages the initial delay.
- Require legion-logging 1.5.0 and legion-settings 1.4.5 or newer. Exercise real LegionIO actor dispatch in development.

## [0.1.19] - 2026-12-18
### Fixed
- Run the full active schedule on the first direct human turn from dormant or dreaming mode. Keep the existing tick budget, forced mode, ambient transitions and idle demotion.
- Restore explicit opt-in for global workspace and metacognition. Missing or incomplete prerequisites defer optional work within the existing budget.
- Report the actual schedule and caller-supplied correlation IDs, measure elapsed time with a monotonic clock, and back off incomplete dreams without claiming completion.
- Accept named mode and phase arguments in the schedule and state helpers.
- Load the standalone tick client's logging dependency without requiring a framework boot.

## [0.1.18] - 2026-10-29
### Added
- Explicit `enabled_optional_phases:` scheduling for `global_workspace` before action selection and `metacognition` after reflection, with unchanged defaults, mode restrictions, prerequisite checks, and budget accounting.
- Expose the selected schedule as `phases_scheduled`; report missing optional handlers as unavailable and unsuccessful prerequisites as deferred.
### Fixed
- Promote dormant and dreaming agents directly to full-active processing for the first human or high-salience signal, retaining cooldowns and one-cycle overrides.
- Distinguish successful dreams from deferred, failed, unhandled, or budget-skipped dreams; expose `last_dream_deferred_at` and preserve backoff without claiming completion.
- Back off interrupted dreams before propagating handler exceptions, avoiding immediate replay of earlier effects.
- Measure execution budgets and elapsed durations with the monotonic clock. Existing phase schedules and budgets are unchanged.
- Load the standalone client's logging dependency without relying on framework boot or spec helpers.
- Treat empty dream results as incomplete instead of recording a successful cycle.

## [0.1.17] - 2026-05-07
### Fixed
- Removed the unused forced-mode expiration instance variable while preserving one-cycle forced mode behavior.

## [0.1.16] - 2026-04-27
### Fixed
- Bound `dormant_active` dream execution to a completed cycle, returning to `dormant` afterward instead of rerunning every heartbeat
- Add finite dream tick budget and completion backoff before another idle dream cycle can start

## [0.1.15] - 2026-04-22
### Fixed
- `set_mode` is now sticky for one tick cycle — `evaluate_mode_transition` won't override a forced mode until the next tick
- PHASES constant corrected to 16 entries (was 23 with duplicates of phases owned by other extensions)
- DREAM_PHASES corrected to 10 entries (was 15)
### Changed
- CLAUDE.md and gemspec description updated to match actual phase/mode counts
- PHASE_BUDGETS documented as informational (not enforced by run_phases)

## [0.1.14] - 2026-04-15
### Changed
- Set `mcp_tools?`, `mcp_tools_deferred?`, and `transport_required?` to `false` — internal cognitive pipeline extension

## [0.1.13] - 2026-04-03

### Changed
- Resolve rubocop offenses: restructure `full_active_cooldown_elapsed` guard returns to conditional expression to satisfy `Legion/Extension/RunnerReturnHash`; add `=> e` capture and log call to `rescue StandardError` in tick actor to satisfy `Legion/RescueLogging/NoCapture`

## [0.1.12] - 2026-03-31

### Added
- Add `partner_reflection` to DREAM_PHASES (10 phases, was 9) for Phase C bond reflection

## [0.1.11] - 2026-03-31

### Added
- `Helpers::Jitter` module with `deterministic_jitter` and `jitter_enabled?` — prevents thundering herd when multiple nodes boot simultaneously
- Tick actor applies deterministic initial jitter before first execution (10% of interval, capped at 15 minutes)
- Jitter is per-task-name deterministic so all nodes handling the same task sleep the same offset
- Configurable via `Legion::Settings[:tick][:jitter_enabled]` (default: `true`)

## [0.1.10] - 2026-03-30

### Fixed
- Add `remote_invocable?` spec to `orchestrator_spec.rb` to prevent regressions on local-dispatch enforcement

## [0.1.9] - 2026-03-30

### Changed
- add rubocop-legion 0.1.7, resolve all offenses

## [0.1.8] - 2026-03-26

### Changed
- fix remote_invocable? to use class method for local dispatch

## [0.1.7] - 2026-03-24

### Added
- `social_cognition`, `theory_of_mind`, and `homeostasis_regulation` phases added to `PHASES` constant (now 16 phases in `full_active` mode)
- Phase budgets redistributed across 16 phases (sum remains 1.0)

## [0.1.6] - 2026-03-24

### Added
- `knowledge_retrieval` phase added to `PHASES` constant (now 13 phases in `full_active` mode)
- `knowledge_retrieval` added to `PHASE_BUDGETS` with 0.05 budget (redistributed from `memory_retrieval` 0.20 -> 0.15)

### Fixed
- `knowledge_retrieval` was defined in GAIA's `PHASE_MAP` but absent from lex-tick's `PHASES` array, making it unreachable during tick execution

## [0.1.5] - 2026-03-23

### Changed
- Add `knowledge_promotion` to DREAM_PHASES (9 phases, was 8) to match dream cycle Apollo integration

## [0.1.4] - 2026-03-22

### Changed
- Downgrade tick complete log line from info to debug level

## [0.1.3] - 2026-03-22

### Changed
- Add legion-cache, legion-crypt, legion-data, legion-json, legion-logging, legion-settings, legion-transport as runtime dependencies
- Replace direct Legion::Logging calls with injected log helper in runners/orchestrator
- Update spec_helper with real sub-gem helper stubs

## [0.1.2] - 2026-03-21

### Fixed
- Remove local path dependency on legion-gaia (use RubyGems)
- Move legion-gaia dev dependency from gemspec to Gemfile (RuboCop Gemspec/DevelopmentDependencies)

## [0.1.1] - 2026-03-20

### Added
- OpenInference AGENT span wrapping for execute_tick orchestrator
- `spec/legion/extensions/tick/actors/tick_spec.rb` (12 examples) — tests for the Tick actor (Every 1s)

## [0.1.0] - 2026-03-13

### Added
- Initial release
