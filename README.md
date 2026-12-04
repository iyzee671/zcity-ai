# ZCAI — Z-City Artificial Intelligence

**ZCAI** is an experimental AI framework for **Garry's Mod Sandbox with Z-City's hooks and systems**, while also supporting Z-City's round-based modes. It uses managed fake clients to bring AI-controlled players into multiplayer servers, with the long-term goal of making them behave like believable participants rather than simple combat NPCs.

The project is being developed around a modular, game-aware architecture: bots perceive the world, maintain their own memories, form beliefs from evidence, evaluate possible actions, and use a navigation system to move through the map. Gamemode-specific knowledge and behavior are kept separate from the generic AI systems wherever possible.

> **Development status: experimental / work in progress.** The framework, fake-client lifecycle, navigation, perception, memory, generic knowledge, evidence intake, and per-bot cross-modal processing are implemented. The first Sandbox social behavior has been validated in-game: bots can select a visible neutral player, approach, wave, and say "hi". A separate one-shot conversation layer schedules a random phrase and a Z-City thumb-up gesture after that greeting; its live diagnostics show successful follow-ups. A narrow inbound social-signal layer recognizes directed human waves, identifiable “hi” voice assets, and Z-City thumb-up gestures, then queues a context-checked response. A broader social-perception observer now classifies the actual randomized gesture-wheel outputs and builds a phrase-asset catalog from Z-City's default and context phrase banks. Each bot validates those events against its own visual or audio observations and merges nearby cues into one private familiarity episode. The observer is implemented but still requires live in-game validation. A separate familiarity module records per-bot contact history, interaction counts, response annotations, and recency-decayed familiarity scores. Inbound responses and familiarity values still need live in-game validation. Automatic friendship, trust/reputation learning, hostility inference, invitations, teams, autonomous combat, and complete support for the other registered modes are not implemented.

---

## Project goals

- Create believable AI-controlled players for multiplayer Z-City servers using Garry's Mod fake clients.
- Build a reusable AI framework instead of a collection of unrelated, hard-coded bots.
- Give every bot its own perception, memory, knowledge, and decision state.
- Make bots act on information available to them instead of granting them automatic omniscience.
- Separate generic intelligence systems from Z-City adapters and individual gamemode behavior.
- Use stock Garry's Mod Sandbox as the default open-ended environment, with Z-City round-based modes selected as specialized profiles.
- Support multiple Z-City modes through dedicated behavior profiles built on shared systems.
- Develop and test each subsystem incrementally without destabilizing already-working navigation and lifecycle code.

### Scope

ZCAI's default target is the **stock Sandbox gamemode with Z-City installed or hooking its systems**. In this environment bots are neutral Sandbox inhabitants. When a Z-City round-based mode is explicitly selected, ZCAI switches to that mode's dedicated behavior profile. Bots are managed fake clients, so they participate as player entities and use the framework's server-side lifecycle and input handling; they are not ordinary NPCs or stock NextBots.

The Z-City gamemode source is available at [uzelezz123/Z-City](https://github.com/uzelezz123/Z-City).

---

## Current implementation

This table describes the state of the project, not a promise that every feature is production-ready.

| Subsystem | Status | Current scope |
|---|---|---|
| Modular bootstrapper | Implemented | Discovers modules, adapters, and behavior modes; resolves module dependencies and initializes them in order. |
| Generic framework core | Implemented | Shared configuration, standardized bot state, context construction, lifecycle tracking, and context-provider interfaces. |
| Z-City adapter | Implemented and tested | Connects the generic framework to Z-City round, role, team, relationship, and objective information. |
| Sandbox behavior profile | First cognitive milestone implemented | Activates for stock Garry's Mod Sandbox, starts bots neutral, and runs a mode Think callback. The generic decision system can select a social-approach goal from each bot's own visible-player observations. |
| Social relationships | Foundation implemented | Stores per-bot neutral, ally/friendly, and enemy/hostile dispositions with optional expiry. Disposition remains separate from familiarity; automatic trust, friendship development, hostility inference, invitations, and teams are not implemented yet. |
| Sandbox familiarity memory | Implemented; live validation pending | Remembers each bot’s own inbound and outbound contact history per player, counts distinct interaction events, annotates replies, and calculates a recency-decayed familiarity score. Memory is session-scoped, bounded, and does not change disposition. |
| Fake-client management | Implemented and tested | Creates and manages bots, tracks lifecycle events, handles deaths and Z-City ragdoll/fake recovery, and leaves subsequent spawning to the gamemode lifecycle. |
| Navigation and locomotion | Implemented; foundational system considered stable | A* navmesh routing, waypoint following, hull traces, route smoothing, obstacle detours, stuck detection, repathing, and debug visualization. |
| Perception | Implemented | Scans nearby entities, classifies them, performs line-of-sight checks, and maintains visible and nearby entity information. |
| Generic memory | Implemented and tested | Stores per-bot entity observations and generic facts, including timestamps, confidence/source metadata, expiry, and pruning. |
| Generic knowledge and beliefs | Implemented and tested | Stores claims, supporting and contradicting evidence, confidence values, expiry, and memory snapshots. Its synthetic self-test passed 60/60 checks across four managed bots. |
| Generic evidence intake | Implemented; in-game validation pending | Registers evidence sources, accepts evidence for existing claims, deduplicates events, tracks provenance, and supports expiry and withdrawal. |
| Visual evidence producer | Implemented and live-tested | Consumes completed perception scans, validates line of sight and field of view, creates short-lived observation claims, and submits deduplicated evidence. |
| Audio perception producer | Implemented; live capture observed | Captures server sound events, estimates per-bot direction and relative range, applies a conservative obstruction penalty, and submits short-lived audio evidence. Synthetic tests and live event capture have been exercised; range and classification tuning remain ongoing. |
| Cross-modal perception | Implemented; live validation pending | Correlates a bot's recent sound observations with its own visible entities using spatial and temporal limits; uses a per-bot evaluation cache and round-robin candidate scan to avoid repeated work while allowing spatial rechecks after meaningful movement. It records uncertain associations without inferring causation. |
| Utility-based decision system | Early implementation; first Sandbox action integrated | Registers actions, checks eligibility, evaluates utility, selects actions, and manages action transitions. The Sandbox social-approach action uses this generic decision API. |
| Z-City social communication bridge | Initial greeting validated in-game | Provides fakeclient-safe phrase playback and gesture execution using Z-City phrase tables, validation hooks, DoAnimationEvent, and hg.RunZManipAnim. Random phrase playback mirrors the normal hg_phrase selection path; custom hand gestures use the same hg.RunZManipAnim dispatcher as hg_hand_gesture. |
| Sandbox cognitive core | Initial approach and greeting validated in-game | Tracks per-bot social need, selects visible neutral/ally players, requests a standoff navigation route, and performs a one-time wave/“hi” greeting. Per-bot greeting success/failure counters and last-result diagnostics are included. | 
| Sandbox conversation layer | Implemented; server diagnostics passed | Observes a successful greeting, waits for gesture/phrase cooldowns, verifies the same target remains visible and nearby, then performs one random phrase plus a thumb-up gesture. Live diagnostics show 10/10 attempted follow-ups completed in the reported test session. |
| Sandbox social signal perception | Implemented; inbound validation pending | Recognizes directed human wave gestures, identifiable hi voice assets, and custom Z-City thumb-up gestures. Signals are evaluated per bot using that bot’s visible-player observations, direction checks, relationship disposition, and cooldowns. Valid observed signals are recorded in private familiarity memory even when a reply is suppressed by cooldown; wave/voice duplicates are merged. Greeting signals trigger a wave/hi reply; thumb-up signals trigger a thumb-up reply. |
| Sandbox randomized social perception | Implemented; in-game validation pending | Classifies the actual randomized gesture-wheel activity and Z-Manip outputs, and maps default/context phrase assets to conservative surface meanings. Each bot validates gestures against its own visual observations and phrases against its own audio-perception events. Nearby outputs become one familiarity episode; unknown class voice lines remain unclassified. A regression fix ensures the first cue is inserted exactly once when an episode is created. The observer does not trigger replies or alter disposition. |
| Homicide behavior | Early implementation | Social positioning and investigation actions are active. Autonomous combat is disabled. |
| Homicide-specific knowledge | Implemented as a separate specialized system | Tracks role-related knowledge, suspicion, player information, and carefully verified witnessed attacks and kills. |
| Combat | Inspection/profile foundation only | Inspects weapons and exposes shared combat information. Autonomous combat execution is disabled. |
| Other behavior modes | Registration scaffolding | Mode definitions exist, but their complete gameplay intelligence is planned work. |

### Important current limitations

- **No autonomous combat.** Bots do not currently run a complete attack, aim, reload, weapon-selection, or tactical combat loop.
- **Evidence-source coverage is incomplete.** Visual observation has passed live in-game checks. Audio capture and per-bot processing have been exercised in-game; range and sound classification still need tuning. Cross-modal association is newly implemented and awaits in-game validation. Damage, death, and interaction producers are not implemented.
- **Mode registration is not mode completion.** A mode definition being present does not mean bots can fully play that mode.
- **Knowledge is per bot.** The generic system does not give every bot a shared omniscient view of the server. Homicide-specific knowledge remains separate from generic knowledge.
- **Sandbox social intelligence is moving into reciprocal interaction and familiarity memory.** Bots have completed the first outbound greeting in-game; the follow-up has passed live server diagnostics. Narrow inbound wave/“hi”/thumb-up reply handling and the broader randomized-wheel perception observer are implemented but still need in-game validation. Per-bot familiarity records who interacted with a bot and how often, but does not imply friendship or trust. Automatic friendship or hostility learning, invitations, and team formation are not implemented.
- **Homicide is a separate behavior profile, not the default.** Its existing role-aware behavior and knowledge remain specialized to Homicide.

---

## Architecture

ZCAI is split into four main layers:

1. **Framework core** — shared state, configuration, lifecycle, context construction, and safe callback handling.
2. **Generic AI modules** — perception, memory, knowledge, evidence intake, decision-making, locomotion, and combat interfaces.
3. **Gamemode adapters** — translate game-specific systems into a standardized framework context. The current adapter targets Z-City.
4. **Behavior modes** — define what a bot should do in a particular mode or variant, using the generic systems rather than reimplementing them.

### High-level information flow

- The **Z-City adapter** supplies game and actor context, such as the active mode, round state, roles, teams, relationships, and available capabilities. When stock Sandbox is active and no Z-City round mode is identified, the **Sandbox behavior profile** becomes the default and bots may act independently of round-state gating.
- **Perception** observes entities and submits visible observations to each bot's **memory**. The separate **visual evidence producer** consumes completed scans, checks line of sight and the bot's view cone, then creates a short-lived claim and submits one evidence event per contact episode. **Audio perception** independently evaluates server sound events for each bot, estimates direction and range, and submits a short-lived audio claim and evidence record. **Cross-modal perception** compares each bot's own recent audio observations with its own visible entities and records conservative spatial-temporal correlations; a per-bot cache suppresses repeated event/entity evaluations, a round-robin cursor keeps candidate processing fair, and spatial rejections can be reconsidered after meaningful movement. It does not infer that a nearby entity caused the sound.
- **Evidence sources** will submit specific events through the generic evidence API. The evidence layer validates and deduplicates those events before passing them to **knowledge**.
- **Knowledge** maintains claims and confidence based on supporting and contradicting evidence.
- **Social relationships** store each bot's own disposition toward each entity. The Sandbox baseline is neutral unless that particular bot has an explicit relationship override.
- The **Sandbox cognitive core** evaluates a per-bot social need against that bot's own visible-player observations and generates a persistent approach goal. After a successful greeting, the separate **Sandbox conversation layer** waits for cooldowns and performs one random phrase and thumb-up gesture if the original target is still visible and nearby.
- The **Sandbox social signal** layer handles replies to a small set of directed cues: waves, greeting voice assets, and thumb-up. The separate **Sandbox social perception** layer recognizes randomized wheel gestures and voice phrase assets more broadly. Gesture observations require that bot's own visual contact; phrase observations require that bot's own audio-perception record. Both layers leave disposition, trust, and team state untouched.
- The **Sandbox familiarity memory** records accepted inbound cues and bot-initiated greetings in that bot's own contact history. Repeated interactions raise a familiarity score, long gaps reduce it, and replies annotate an existing inbound event rather than counting a second encounter. It does not write to the Social Relationships disposition table.
- The framework builds a standardized **context** from the adapter and the bot's own state.
- The **decision system** evaluates registered actions and selects one according to eligibility and utility.
- The Sandbox social action requests a standoff route through **locomotion** and uses the **Z-City communication bridge** to attempt a native wave and greeting. It does not automatically change the target's disposition.

The evidence layer is deliberately not allowed to decide what an event means. A producer must explicitly identify the claim an event supports or contradicts. This prevents every sighting, sound, or damage callback from becoming an unrelated belief.

### Repository layout

The addon itself is in the **zcity_ai/** directory at the repository root.

- **zcity_ai/lua/autorun/server/zcity_ai_bootstrap.lua** — server-side bootstrapper and loader.
- **zcity_ai/lua/autorun/zcity_ai/core.lua** — generic framework core.
- **zcity_ai/lua/autorun/zcity_ai/adapters/** — gamemode adapters.
  - **zcity/adapter.lua** — Z-City integration.
- **zcity_ai/lua/autorun/zcity_ai/modules/** — shared framework and AI modules.
  - **bot_management.lua** — fake-client lifecycle and bot management.
  - **combat.lua** — weapon inspection and combat interfaces.
  - **decision_making.lua** — utility-based action selection.
  - **sandbox_cognition.lua** — per-bot Sandbox needs, social goal generation, approach planning, and greeting action.
  - **sandbox_conversation.lua** — delayed one-shot phrase and gesture follow-ups after greetings.
  - **sandbox_social_signals.lua** — per-bot recognition of directed human waves, “hi” voice assets, and Z-Manip thumb-up gestures, with cooldown-protected replies.
  - **sandbox_social_perception.lua** — per-bot recognition of randomized Z-City act/Z-Manip gestures and phrase assets, validated against that bot’s visibility or hearing and merged into familiarity episodes without inferring intent.
  - **sandbox_familiarity.lua** — per-bot social contact history, event counts, reply annotations, recency decay, and familiarity diagnostics.
  - **evidence.lua** — generic evidence intake and routing.
  - **visual_evidence.lua** — line-of-sight and field-of-view validated visual-observation evidence producer.
  - **audio_perception.lua** — per-bot spatial sound evaluation, memory integration, and audio evidence producer.
  - **cross_modal_perception.lua** — per-bot correlation of recent sound events with independently visible entities.
  - **framework_diagnostics.lua** — framework and context diagnostics.
  - **gamemode_awareness.lua** — Z-City mode, round, role, team, relationship, and objective awareness.
  - **homicide_behavior.lua** — early Homicide actions.
  - **homicide_knowledge.lua** — specialized Homicide knowledge and witness evaluation.
  - **knowledge.lua** — generic claims, evidence, and belief confidence.
  - **locomotion.lua** — navigation and movement.
  - **memory.lua** — generic per-bot memory.
  - **mode_runtime.lua** — behavior-mode lifecycle and context integration.
  - **perception.lua** — entity scanning and visibility.
  - **social_relationships.lua** — per-bot social dispositions and relationship diagnostics.
  - **zcity_communication.lua** — fakeclient-safe Z-City phrase and gesture execution.
- **zcity_ai/lua/autorun/zcity_ai/modes/** — registered behavior-mode definitions, including the default **sandbox.lua** profile.

---

## Installation

ZCAI is intended to run on the **server**.

1. Make sure Garry's Mod and the Z-City gamemode are installed on the server.
2. Download or clone this repository.
3. Copy the repository's **zcity_ai/** folder into the server's **garrysmod/addons/** directory.
4. Confirm the resulting structure includes **garrysmod/addons/zcity_ai/lua/autorun/server/zcity_ai_bootstrap.lua**.
5. Start or restart the server with Z-City active.
6. Check the server console for ZCAI bootstrap, module initialization, and adapter-selection messages.

Use a map with a valid navmesh for navigation testing. Locomotion relies on navmesh areas to construct routes; maps without a usable navmesh cannot be expected to support the current navigation system.

### First checks

Run these commands from the server console after the addon has loaded:

- **zcity_ai_framework_status** — module, adapter, behavior-mode, and context-provider status.
- **zcity_ai_gamemode** — Z-City mode and round awareness diagnostics.
- **zcity_ai_status** — managed bot and navigation status.
- **zcity_ai_spawn** — spawn a managed test bot using the bot manager.
- **zcity_ai_debug** — toggle or inspect navigation debug output, depending on its current command implementation.
- **zcity_ai_sandbox_brain_test** — run synthetic utility, disposition, cooldown, dependency, and per-bot isolation checks.
- **zcity_ai_sandbox_brain** — inspect each bot's social intent, target, need level, route and greeting statistics.
- **zcity_ai_sandbox_conversation_test** — test follow-up eligibility, cooldown timing, dependencies, and per-bot isolation.
- **zcity_ai_sandbox_conversation** — inspect pending and completed post-greeting interactions.
- **zcity_ai_sandbox_social_signals_test** — test recognized signal categories, phrase filtering, cooldown boundaries, observer dependencies, and per-bot isolation.
- **zcity_ai_sandbox_social_signals** — inspect inbound signals and bot responses.
- **zcity_ai_sandbox_social_perception_test** — test randomized gesture/phrase classification, per-bot visual/audio validation dependencies, episode merging and state isolation.
- **zcity_ai_sandbox_social_perception** — inspect recently observed social expressions and per-bot familiarity episodes.
- **zcity_ai_sandbox_social_perception_rebuild** — rebuild the Z-City default/context phrase asset catalog.
- **zcity_ai_sandbox_familiarity_test** — test familiarity scoring, recency decay, bounded levels, contact recording, reply annotation, and per-bot isolation.
- **zcity_ai_sandbox_familiarity** — inspect each bot’s remembered contacts and familiarity levels.

Start with a small number of bots while testing. More bots increase the amount of perception, memory, decision, and navigation work performed by the server.

---

## Diagnostic commands

Commands are server-side. Commands that check authorization must be run from the server console or by an authorized administrator.

### Framework and bot management

| Command | Purpose |
|---|---|
| zcity_ai_framework_status | Reports bootstrap state, initialized modules, adapters, behavior modes, and context providers. |
| zcity_ai_context | Prints the standardized context built for managed bots. |
| zcity_ai_gamemode | Reports engine gamemode, Sandbox fallback detection, and Z-City mode/round information. |
| zcity_ai_mode_status | Reports active behavior-mode runtime state. |
| zcity_ai_spawn | Spawns a managed bot. |
| zcity_ai_remove | Removes a managed bot. |
| zcity_ai_status | Reports managed bot status. |
| zcity_ai_roundgate | Inspects round-aware bot lifecycle gating. |
| zcity_ai_recover | Inspects or requests fake/ragdoll recovery handling. |
| zcity_ai_probe | Runs bot-management diagnostics. |

### Navigation

| Command | Purpose |
|---|---|
| zcity_ai_debug | Navigation debug visualization and diagnostics. |
| zcity_ai_repath | Requests navigation repathing. |
| zcity_ai_speed | Inspects or changes the locomotion speed setting. |

### Perception, memory, knowledge, and evidence

| Command | Purpose |
|---|---|
| zcity_ai_memory | Reports per-bot memory state and stored observations/facts. |
| zcity_ai_knowledge | Reports generic knowledge claims and belief state. |
| zcity_ai_knowledge_test | Runs the generic knowledge synthetic self-test. |
| zcity_ai_evidence | Reports evidence intake state and statistics. |
| zcity_ai_evidence_records | Lists stored evidence records. |
| zcity_ai_evidence_sources | Lists registered evidence sources and defaults. |
| zcity_ai_evidence_test | Runs the evidence API checks and cleanup-ordering regression test. |
| zcity_ai_visual_evidence | Reports visual contact tracking and visual evidence statistics. |
| zcity_ai_visual_evidence_test | Runs an end-to-end claim, submission, deduplication, withdrawal, and cleanup test. |
| zcity_ai_audio_perception | Reports sound-event queue, per-bot hearing statistics, and the latest audio observation. |
| zcity_ai_audio_perception_test | Runs a synthetic end-to-end audio evaluation, memory, knowledge, evidence, deduplication, and cleanup test. |
| zcity_ai_cross_modal | Reports per-bot cross-modal associations and correlation statistics. |
| zcity_ai_cross_modal_test | Tests spatial/temporal matching, rejection boundaries, exact source correspondence, pair caching, and source registration. |
| zcity_ai_social | Reports per-bot explicit social dispositions. |
| zcity_ai_social_test | Tests neutral defaults, friendly/hostile overrides, clearing, and per-bot relationship isolation. |
| zcity_ai_sandbox_brain | Reports per-bot Sandbox intent, social need, target, route and greeting state. |
| zcity_ai_sandbox_brain_test | Runs 14 synthetic scoring, hostility exclusion, distance, need, cooldown, dependency, greeting-counter and per-bot isolation checks. |
| zcity_ai_sandbox_conversation | Reports per-bot pending and completed follow-up interactions. |
| zcity_ai_sandbox_conversation_test | Tests greeting detection, cooldown timing, communication dependencies, and per-bot isolation. |
| zcity_ai_sandbox_social_signals | Reports inbound waves, greeting voice assets, thumb-up gestures, pending replies, and response statistics. |
| zcity_ai_sandbox_social_signals_test | Runs 14 checks for wave/phrase/gesture classification, false-positive rejection, response cooldowns, deferred phrase/gesture readiness, observers, and per-bot isolation. |
| zcity_ai_sandbox_social_perception | Reports recently observed randomized Z-City social expressions and per-bot familiarity episodes. |
| zcity_ai_sandbox_social_perception_test | Tests wheel gesture/phrase classification, per-bot visual/audio validation dependencies, episode merging, and isolation. |
| zcity_ai_sandbox_social_perception_rebuild | Rebuilds the default and context phrase asset catalog from Z-City's live phrase tables. |
| zcity_ai_sandbox_familiarity | Reports remembered contacts, familiarity scores/levels, interaction direction, replies, and retention. |
| zcity_ai_sandbox_familiarity_test | Tests unknown defaults, repeated-interaction growth, recency decay, score bounds, inbound/outbound recording, response annotation, state isolation, and separation from disposition. |
| zcity_ai_communication | Reports Z-City phrase/gesture capabilities and bridge statistics, including random phrase playback. |

### Homicide diagnostics

| Command | Purpose |
|---|---|
| zcity_ai_homicide_behavior | Reports Homicide behavior state and action information. |
| zcity_ai_homicide_knowledge | Reports Homicide-specific knowledge. |
| zcity_ai_homicide_witness | Reports witness-evaluation settings and statistics. |

Command arguments and behavior may evolve as the framework develops. Check the relevant module source when a command's exact syntax is needed.

---

## Roadmap

The roadmap is organized around making the **generic AI foundation reliable first**, then building complete mode-specific behavior on top of it. Phases may overlap, and priorities may change as in-game testing reveals problems.

Legend: **Complete** means implemented and tested to the current milestone; **In progress** means code exists but needs more integration or validation; **Planned** means not yet implemented.

### Phase 0 — Framework and lifecycle foundation

**Status: Complete**

- [x] Establish a server-side bootstrapper and automatic module discovery.
- [x] Add dependency-aware module initialization.
- [x] Add adapter and behavior-mode registries.
- [x] Create a generic framework core and standardized per-bot state.
- [x] Add context providers and safe lifecycle callbacks.
- [x] Implement managed fake-client creation and cleanup.
- [x] Respect Z-City round and death lifecycle rather than autonomously respawning bots.
- [x] Handle Z-City fake/ragdoll recovery through the gamemode lifecycle.

### Phase 1 — Navigation and locomotion

**Status: Implemented; foundational system considered stable**

- [x] Build A* navigation over the map navmesh.
- [x] Discover connected navmesh areas and generate route waypoints.
- [x] Follow routes using player-sized hull traces.
- [x] Smooth routes where line of sight allows.
- [x] Detect and navigate around local obstacles.
- [x] Persist detour targets and avoid repeatedly selecting the same blocked route.
- [x] Recalculate routes when progress or obstacle checks require it.
- [x] Detect stuck states using movement progress.
- [x] Add emergency recovery and route-resumption logic.
- [x] Add path and movement diagnostics.
- [ ] Continue regression testing across different maps, navmeshes, and player counts.
- [ ] Tune movement for different stances, speeds, and Z-City movement states without regressing the stable pathing foundation.

### Phase 2 — Perception and generic memory

**Status: Implemented and tested**

- [x] Scan nearby entities.
- [x] Classify players, NPCs, weapons, and other entity categories.
- [x] Track visible and nearby entities.
- [x] Perform line-of-sight checks.
- [x] Record first-seen and last-seen observations.
- [x] Maintain independent memory for each bot.
- [x] Store generic facts with source, confidence, and optional expiry.
- [x] Prune stale observations and invalid references.
- [x] Preserve compatibility with the early Homicide behavior system.
- [ ] Expand perception beyond basic entity visibility.
- [ ] Add more deliberate attention and observation scheduling.
- [ ] Add sound and event perception through dedicated source integrations.

### Phase 3 — Generic knowledge and beliefs

**Status: Implemented and tested**

- [x] Represent knowledge as claims about subjects and predicates.
- [x] Attach supporting or contradicting evidence to claims.
- [x] Calculate confidence from prior belief and weighted evidence.
- [x] Recalculate beliefs when evidence is added, removed, or expires.
- [x] Track evidence provenance and optional entity references.
- [x] Synchronize generic belief snapshots with memory.
- [x] Add diagnostics and synthetic self-tests.
- [x] Pass the current in-game knowledge test: 60/60 checks across four managed bots.
- [ ] Add broader tests for conflicting, repeated, and long-lived evidence.
- [ ] Define consistent conventions for claim identifiers and categories across source modules.

### Phase 4 — Generic evidence acquisition

**Status: Implemented; in-game validation pending**

- [x] Add a generic evidence source registry.
- [x] Normalize event IDs, claims, stances, and evidence parameters.
- [x] Route evidence into the generic knowledge system.
- [x] Deduplicate repeated source events per bot and claim.
- [x] Track provenance, source weights, confidence strength, metadata, and expiry.
- [x] Support evidence withdrawal and capacity pruning.
- [x] Add evidence diagnostics and a preflight test.
- [x] Add an end-to-end synthetic test for claim creation, evidence submission, deduplication, withdrawal, and cleanup.
- [ ] Run the evidence preflight and end-to-end tests in a live server session.
- [ ] Confirm capacity pruning and entity-reference cleanup under sustained activity.
- [ ] Document stable event-ID conventions for every producer.

### Phase 5 — Live evidence sources

**Status: In progress — visual source live-tested; audio source implemented, in-game validation pending**

Connect real game events to the generic evidence intake layer. Each producer must apply its own validity checks and submit evidence only for claims that the event can reasonably support.

- [x] **Visual observation:** submit short-lived evidence for new visual-contact episodes, gated by line of sight and the bot's view cone. Consecutive scans do not create duplicate evidence.
- [x] Validate visual-observation claims and event statistics in a live server session.
- [x] **Audio perception implementation:** capture spatial sound events, evaluate audibility independently per bot, estimate direction and relative range, apply an obstruction penalty, and submit short-lived evidence.
- [x] Exercise live audio event capture and per-bot event processing; continue tuning sound-name classification and estimated ranges.
- [ ] **Damage events:** distinguish damage attempted from damage actually taken; validate attacker, victim, and observer context.
- [ ] **Death events:** record what a bot could actually observe and separate direct observation from inference.
- [x] **Cross-modal association:** correlate recent audio observations with independently visible entities using conservative time and distance limits; record uncertainty rather than inferring causation.
- [ ] Validate cross-modal associations and false-positive rates in a live server session.
- [ ] **Interactions:** record witnessed weapon changes, item use, doors, pickups, and other relevant interactions.
- [ ] Add source-specific validation, deduplication, cooldowns, and evidence lifetimes.
- [ ] Make evidence quality depend on what the observer could perceive: distance, line of sight, view direction, occlusion, and event type.
- [ ] Keep source integrations generic wherever possible; move gamemode interpretation into adapters or behavior modules.

### Phase 6 — General decision-making and action library

**Status: In progress**

The utility-based decision framework is present. Homicide's early social actions and the first Sandbox cognitive action use it. Sandbox currently has a first-pass social need and goal loop; its in-game routing and phrase/gesture execution still need validation.

- [x] Register actions with eligibility and utility callbacks.
- [x] Evaluate action availability against standardized context.
- [x] Select actions using utility scores.
- [x] Support action start, update, and stop lifecycles.
- [x] Support explicit navigation goals from behavior actions.
- [x] Implement initial Homicide social-positioning and investigation actions.
- [x] Add per-bot Sandbox social-need state and utility-scored visible-player goal generation.
- [x] Add a Sandbox social-approach action with a standoff A* route and goal persistence.
- [x] Add a Z-City bridge for fakeclient-safe greeting phrases and gestures.
- [x] Validate the approach, wave, and “hi” greeting in-game with managed fakeclients.
- [x] Implement one delayed random phrase and thumb-up gesture after a successful greeting.
- [x] Validate the delayed phrase and thumb-up follow-up through live server diagnostics (10/10 attempted follow-ups completed in the reported test session).
- [x] Implement per-bot inbound recognition for directed human wave gestures, “hi” voice assets, and Z-Manip thumb-up gestures.
- [ ] Validate inbound social-signal detection and bot replies in-game with managed fakeclients. Cooldown-aware deferral is implemented so valid greetings wait for the required phrase and gesture channels.
- [x] Recognize the actual randomized Z-City gesture-wheel outputs and classify phrase assets from the default/context voice banks; preserve unknown expressions without inventing intent.
- [x] Validate each gesture against per-bot visual observation and each phrase against per-bot audio perception; merge nearby outputs into one familiarity episode.
- [ ] Validate randomized wheel recognition and gesture/phrase episode merging in-game.
- [x] Add per-bot familiarity memory for accepted incoming greetings/gestures and autonomous outbound greetings.
- [x] Track interaction direction, event type, bounded contact history, reply annotations, and recency-decayed familiarity without changing disposition.
- [ ] Validate repeated interactions, familiarity growth/decay, and independent memories across multiple bots in-game.
- [ ] Build generic idle, explore, follow, move-to, investigate, and regroup actions.
- [ ] Add generic threat assessment and flee/retreat behavior.
- [ ] Add context-aware action interruption and recovery.
- [ ] Reduce oscillation between actions using cooldowns, commitment windows, and transition costs.
- [ ] Add action diagnostics explaining eligibility, utility, and selection.
- [ ] Separate strategic goals from short-term movement and tactical actions.
- [ ] Expand Sandbox needs and goals beyond first-contact greetings.
- [ ] Add familiarity, trust, reputation, invitations, and explicit team negotiation without granting shared omniscient knowledge.

### Phase 7 — Combat intelligence

**Status: Planned; execution intentionally disabled**

Combat should be developed only after the perception, knowledge, decision, and interaction foundations are reliable.

- [x] Inspect active weapons and expose weapon profiles.
- [x] Track weapon state and weapon changes.
- [ ] Build target evaluation based on visibility, threat, range, and available knowledge.
- [ ] Implement weapon selection based on weapon capabilities and situation.
- [ ] Implement aiming and firing with controlled accuracy and reaction time.
- [ ] Implement reload and ammunition management.
- [ ] Add cover seeking, peeking, suppression awareness, and tactical repositioning.
- [ ] Add melee behavior and weapon-specific handling.
- [ ] Make combat decisions consistent with each bot's role, knowledge, and current objective.
- [ ] Test combat separately from full behavior modes before enabling it in live mode logic.

### Phase 8 — Complete Homicide behavior

**Status: In progress; first mode target**

Homicide is the first mode receiving actual behavior integration. Its specialized role and witness knowledge remains separate from the generic knowledge foundation while the two systems mature.

- [x] Detect Homicide mode and track its variants.
- [x] Build a Z-City adapter context for actor roles, teams, and round state.
- [x] Maintain per-bot role-specific knowledge and player information.
- [x] Track suspicion and evidence in the Homicide-specific knowledge system.
- [x] Verify witnessed attacks and kills using observer activity, range, view direction, and line of sight.
- [x] Add initial social positioning and investigation behavior.
- [ ] Complete innocent survival and investigation behavior.
- [ ] Complete traitor concealment, target selection, and coordination.
- [ ] Add behavior for special roles such as gunners and police.
- [ ] Add accomplice awareness and role-appropriate group coordination.
- [ ] Add weapon and combat decisions once generic combat is ready.
- [ ] Implement complete behavior for Standard, State of Emergency, Gun Free Zone, and Wild West variants.
- [ ] Test the full round lifecycle, including role assignment, deaths, spectators, and round transitions.

### Phase 9 — Additional Z-City modes

**Status: Planned**

The repository contains mode definitions for these modes, but they are scaffolding rather than complete gameplay implementations. Reuse the generic systems and implement each mode as its own behavior profile.

- [ ] **Team Deathmatch (TDM):** team recognition, combat coordination, target prioritization, and regrouping.
- [ ] **Long TDM:** extended engagements, longer-term positioning, and resource management.
- [ ] **Deathmatch:** free-for-all threat recognition, individual survival, and target selection.
- [ ] **Gang Wars:** faction recognition, ally coordination, enemy detection, and tactical retreat.
- [ ] **CO-OP:** objective awareness, threat prioritization, teammate assistance, and scenario progression.
- [ ] **Riot:** asymmetric police/protester behavior, crowd awareness, and group tactics.
- [ ] **PathOwOgen:** infection-state awareness, survivor/infected behavior, threat avoidance, and extraction.
- [ ] Add mode-specific diagnostics and test scenarios for each supported mode.

### Phase 10 — World interaction and situational behavior

**Status: Planned**

- [ ] Interact with doors and other usable world entities.
- [ ] Pick up, inspect, and use weapons and equipment.
- [ ] Evaluate health, ammunition, and other resources.
- [ ] Navigate to and interact with mode objectives.
- [ ] Use contextual animations and movement states where the gamemode supports them.
- [ ] Handle blocked interactions, failed use attempts, and interrupted tasks.
- [ ] Add map-objective and environmental awareness without hard-coding individual maps where avoidable.

### Phase 11 — Multi-bot coordination

**Status: Planned**

- [ ] Add explicit communication and information-sharing rules.
- [ ] Allow bots to share selected observations or claims when they have a plausible way to communicate them.
- [ ] Preserve the distinction between personal knowledge and communicated knowledge.
- [ ] Add group roles, leader/follower behavior, and coordinated movement.
- [ ] Support coordinated investigation, defense, retreat, and combat.
- [ ] Prevent shared information from becoming an accidental omniscient server-wide knowledge pool.

### Phase 12 — Testing, performance, and release readiness

**Status: Ongoing / planned**

- [ ] Maintain synthetic tests for memory, knowledge, evidence, and decision subsystems.
- [ ] Build repeatable in-game test scenarios using managed fake clients.
- [ ] Test with multiple bots, different maps, and varying navmesh quality.
- [ ] Profile perception frequency, evidence volume, memory growth, decision evaluation, and navigation cost.
- [ ] Add configuration documentation and safe defaults for server owners.
- [ ] Add regression checks for bot lifecycle, round transitions, and locomotion.
- [ ] Document supported Z-City versions and known limitations.
- [ ] Establish a versioning and release process once the core behavior is stable.

---

## Development principles

- **Generic first, mode-specific second.** Shared mechanics belong in generic modules. Rules about roles, teams, objectives, and mode events belong in adapters or behavior profiles.
- **No assumed omniscience.** A bot should act on its own observations, memories, and communicated information.
- **Evidence is not a conclusion.** Producers report what happened; knowledge evaluates what that means for a claim.
- **Preserve working systems.** Navigation and lifecycle are foundational. New features should integrate with them rather than casually replacing tested logic.
- **Incremental in-game validation.** A module loading successfully is not the same as a feature behaving correctly in a live round.
- **Diagnostics are part of the system.** Every major subsystem should expose enough state to explain what the bot perceived, believed, selected, and attempted.

## Contributing and bug reports

ZCAI is under active development. When reporting a bug, include:

- Garry's Mod and Z-City versions or commits, if known.
- Map name and whether it has a valid navmesh.
- Number of managed bots.
- The relevant ZCAI console command output.
- Server-console errors and a short reproduction sequence.
- Whether the issue occurs consistently or only in a particular mode or round state.

Changes to generic modules should avoid embedding assumptions about a specific Z-City mode. Behavior changes should be tested against the existing bot lifecycle and locomotion systems.

## License

There is currently no **LICENSE** file in this repository. Until a license is added, do not assume that the code is available for redistribution, modification, or reuse under an open-source license.
