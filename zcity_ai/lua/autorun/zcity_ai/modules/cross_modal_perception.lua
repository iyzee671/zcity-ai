--[[
    ZCAI - Cross-Modal Perception
    Version: 1.1.0

    Responsibilities:
      - Compare each bot's recent audio observations with its own visible entities
      - Detect conservative spatial and temporal correlations
      - Preserve the distinction between hearing and seeing
      - Record associations as uncertain knowledge with cross-modal evidence
      - Cache evaluated event/entity pairs per bot
      - Recheck spatial rejections after meaningful entity movement
      - Scan candidates fairly with a round-robin cursor
      - Expose diagnostics and synthetic evaluation tests

    Important:
      - A nearby entity is not assumed to have caused a sound.
      - An emitting entity is provenance, not proof of intent or action.
      - No shooter, attacker, or hostile-role inference is made.
      - All associations are private to the observing bot.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("cross_modal_perception", {

    Priority = 50,

    Dependencies = {
        "bot_management",
        "perception",
        "memory",
        "knowledge",
        "evidence",
        "audio_perception",
        "visual_evidence"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config
        local Memory = framework.Memory
        local Knowledge = framework.Knowledge
        local Evidence = framework.Evidence
        local Audio = framework.AudioPerception
        local Visual = framework.VisualEvidence

        if not istable(Memory) or
            not isfunction(Memory.SetFact) then
            framework.Log("[CROSS-MODAL] Memory API unavailable.")
            return false
        end

        if not istable(Knowledge) or
            not isfunction(Knowledge.CreateClaim) or
            not isfunction(Knowledge.ForgetClaim) then
            framework.Log("[CROSS-MODAL] Knowledge API unavailable.")
            return false
        end

        if not istable(Evidence) or
            not isfunction(Evidence.RegisterSource) or
            not isfunction(Evidence.Submit) or
            not isfunction(Evidence.Withdraw) then
            framework.Log("[CROSS-MODAL] Evidence API unavailable.")
            return false
        end

        if not istable(Audio) or
            not isfunction(Audio.GetState) then
            framework.Log("[CROSS-MODAL] Audio perception API unavailable.")
            return false
        end

        if not istable(Visual) or
            not isfunction(Visual.GetState) then
            framework.Log("[CROSS-MODAL] Visual evidence API unavailable.")
            return false
        end

        local function SetDefault(key, value)
            if CONFIG[key] == nil then CONFIG[key] = value end
        end

        SetDefault("CrossModalEnabled", true)
        SetDefault("CrossModalMaxTimeDifference", 2.5)
        SetDefault("CrossModalMaxSpatialDistance", 350)
        SetDefault("CrossModalAssociationLifetime", 15)
        SetDefault("CrossModalClaimLifetime", 12)
        SetDefault("CrossModalEvidenceLifetime", 10)
        SetDefault("CrossModalPruneInterval", 1)
        SetDefault("CrossModalMaxAssociationsPerThink", 8)
        SetDefault("CrossModalMaxPairChecksPerThink", 96)
        SetDefault("CrossModalPairCacheLifetime", 5)
        SetDefault("CrossModalPairCacheMaxEntries", 2048)
        SetDefault("CrossModalPairRetryMovement", 64)

        local function Log(message)
            framework.Log("[CROSS-MODAL] " .. tostring(message))
        end

        local function Clamp(value, minimum, maximum)
            return math.max(minimum, math.min(maximum, tonumber(value) or minimum))
        end

        local function CopyVector(value)
            if not isvector(value) then return nil end
            return Vector(value.x, value.y, value.z)
        end

        local function CountEntries(values)
            local count = 0
            if istable(values) then
                for _ in pairs(values) do count = count + 1 end
            end
            return count
        end

        local registered = Evidence.GetSource("cross_modal")
        if not registered then
            local ok, result = Evidence.RegisterSource("cross_modal", {
                Name = "Cross-modal correlation",
                Description = "A bot independently heard a sound and visually observed an entity nearby in space and time. This does not establish causation.",
                Weight = 0.55,
                Strength = 0.55,
                DefaultTTL = 10
            })
            if not ok then
                Log("Could not register evidence source: " .. tostring(result))
                return false
            end
        end

        framework.CrossModalPerception = {}
        local API = framework.CrossModalPerception
        API.Version = "1.1.0"
        API.Schema = 2

        framework.CrossModalSequence = math.max(
            math.floor(tonumber(framework.CrossModalSequence) or 0), 0
        )

        local function NextSerial()
            framework.CrossModalSequence = framework.CrossModalSequence + 1
            return framework.CrossModalSequence
        end

        function API.CreateState()
            return {
                Schema = API.Schema,
                Associations = {},
                EvaluatedPairs = {},
                NextAudioIndex = 1,
                NextVisibleIndex = 1,
                LastPruneAt = 0,
                Statistics = {
                    PairsEvaluated = 0,
                    AssociationsCreated = 0,
                    ExactSourceMatches = 0,
                    SpatialMatches = 0,
                    RejectedByTime = 0,
                    RejectedByDistance = 0,
                    DuplicatePairs = 0,
                    PairCacheSkips = 0,
                    PairCacheRetries = 0,
                    PairCachePruned = 0,
                    PairCacheEvictions = 0,
                    SubmissionFailures = 0,
                    MemoryWriteFailures = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then return nil end
            if not istable(state.crossModal) or state.crossModal.Schema ~= API.Schema then
                state.crossModal = API.CreateState()
            end
            return state.crossModal
        end

        function API.GetState(bot)
            if not IsValid(bot) or not isfunction(framework.GetBotState) then return nil end
            local state = framework.GetBotState(bot)
            if not state then return nil end
            return API.EnsureState(bot, state)
        end

        -- Stable identity for one sound event observed in relation to one entity.
        function API.GetPairCacheKey(audioEvent, entity)
            if not istable(audioEvent) or not IsValid(entity) then
                return nil
            end

            local eventID = audioEvent.EventID or audioEvent.ID
            if eventID == nil then return nil end

            return tostring(eventID) .. ":" .. tostring(entity:EntIndex())
        end

        -- Successful associations stay cached for the event lifetime.
        -- Spatial rejections are retried only after meaningful entity movement.
        function API.ShouldReevaluateCachedPair(record, observation, movementThreshold)
            if not istable(record) then return true end
            if record.Outcome ~= "spatial_reject" then return false end

            local previousPosition = record.Position
            local currentPosition = istable(observation) and observation.Position or nil
            if not isvector(previousPosition) or not isvector(currentPosition) then
                return true
            end

            movementThreshold = math.max(tonumber(movementThreshold) or 64, 0)
            return previousPosition:Distance(currentPosition) >= movementThreshold
        end

        -- Pure evaluation: no state mutation, claims, or evidence submission.
        function API.EvaluatePair(audioEvent, entity, observation, now, options)
            if not istable(audioEvent) or
                not IsValid(entity) or
                not istable(observation) then
                return false, "invalid_arguments"
            end

            options = istable(options) and options or {}
            now = tonumber(now) or CurTime()

            local audioPosition = audioEvent.Position
            local visualPosition = observation.Position
            if not isvector(audioPosition) or not isvector(visualPosition) then
                return false, "missing_position"
            end

            local eventAt = tonumber(audioEvent.CreatedAt) or tonumber(audioEvent.CapturedAt)
            local visibleAt = tonumber(observation.ObservedAt) or tonumber(observation.LastSeen)
            if not visibleAt then
                visibleAt = tonumber(options.VisibleAt)
            end
            if not eventAt or not visibleAt then
                return false, "missing_timestamp"
            end

            local timeDifference = math.abs(eventAt - visibleAt)
            local maximumTime = math.max(
                tonumber(options.MaxTimeDifference) or
                tonumber(CONFIG.CrossModalMaxTimeDifference) or 2.5,
                0
            )
            if timeDifference > maximumTime then
                return false, "outside_time_window", {
                    TimeDifference = timeDifference,
                    MaximumTimeDifference = maximumTime
                }
            end

            local sourceIndex = tonumber(audioEvent.SourceEntityIndex) or
                tonumber(audioEvent.SourceIndex) or 0
            local exactSourceMatch = sourceIndex > 0 and
                sourceIndex == entity:EntIndex()

            local distance = audioPosition:Distance(visualPosition)
            local maximumDistance = math.max(
                tonumber(options.MaxSpatialDistance) or
                tonumber(CONFIG.CrossModalMaxSpatialDistance) or 350,
                0
            )

            if not exactSourceMatch and distance > maximumDistance then
                return false, "outside_spatial_window", {
                    SpatialDistance = distance,
                    MaximumSpatialDistance = maximumDistance,
                    TimeDifference = timeDifference
                }
            end

            return true, {
                ExactSourceMatch = exactSourceMatch,
                SpatialDistance = distance,
                TimeDifference = timeDifference,
                AudioCategory = isstring(audioEvent.Category) and audioEvent.Category or "other",
                SoundEventID = tostring(audioEvent.EventID or audioEvent.ID or "unknown"),
                EntityIndex = entity:EntIndex(),
                AudioPosition = CopyVector(audioPosition),
                VisualPosition = CopyVector(visualPosition)
            }
        end

        local function BuildIdentifiers(audioEvent, entity)
            local soundID = tostring(audioEvent.EventID or "sound")
            soundID = string.gsub(soundID, "[^%w_%-]", "_")
            if #soundID > 72 then soundID = string.sub(soundID, 1, 72) end

            local entityIndex = entity:EntIndex()
            local serial = NextSerial()
            local suffix = tostring(entityIndex) .. "_" .. tostring(serial)
            return "cross_modal_" .. soundID .. "_" .. suffix,
                "cross_modal_event_" .. soundID .. "_" .. suffix
        end

        function API.Prune(bot, state, now)
            local cross = API.EnsureState(bot, state)
            if not cross then return 0 end

            now = tonumber(now) or CurTime()
            if now - (cross.LastPruneAt or 0) <
                math.max(tonumber(CONFIG.CrossModalPruneInterval) or 1, 0.1) then
                return 0
            end
            cross.LastPruneAt = now

            local removed = 0
            local associationLifetime = math.max(
                tonumber(CONFIG.CrossModalAssociationLifetime) or 15, 1
            )

            for key, record in pairs(cross.Associations) do
                if not istable(record) or
                    now - (tonumber(record.CreatedAt) or 0) > associationLifetime then
                    cross.Associations[key] = nil
                    removed = removed + 1
                end
            end

            local cacheLifetime = math.max(
                tonumber(CONFIG.CrossModalPairCacheLifetime) or 5, 1
            )
            local cacheLimit = math.floor(Clamp(
                CONFIG.CrossModalPairCacheMaxEntries or 2048,
                128,
                8192
            ))
            local cacheRecords = {}
            local cacheCount = 0

            for key, record in pairs(cross.EvaluatedPairs) do
                local evaluatedAt = istable(record) and
                    tonumber(record.EvaluatedAt) or nil

                if not evaluatedAt or now - evaluatedAt > cacheLifetime then
                    cross.EvaluatedPairs[key] = nil
                    cross.Statistics.PairCachePruned =
                        cross.Statistics.PairCachePruned + 1
                    removed = removed + 1
                else
                    cacheCount = cacheCount + 1
                    cacheRecords[#cacheRecords + 1] = {
                        Key = key,
                        EvaluatedAt = evaluatedAt
                    }
                end
            end

            if cacheCount > cacheLimit then
                table.sort(cacheRecords, function(a, b)
                    return a.EvaluatedAt < b.EvaluatedAt
                end)

                local excess = cacheCount - cacheLimit
                for index = 1, excess do
                    local record = cacheRecords[index]
                    if record then
                        cross.EvaluatedPairs[record.Key] = nil
                        cross.Statistics.PairCacheEvictions =
                            cross.Statistics.PairCacheEvictions + 1
                        removed = removed + 1
                    end
                end
            end

            return removed
        end

        function API.TryAssociate(bot, state, audioEvent, entity, observation, now, options)
            if not IsValid(bot) or not IsValid(entity) then
                return false, "invalid_entity"
            end
            local cross = API.EnsureState(bot, state)
            if not cross then return false, "invalid_state" end

            now = tonumber(now) or CurTime()
            cross.Statistics.PairsEvaluated =
                cross.Statistics.PairsEvaluated + 1

            local accepted, evaluation =
                API.EvaluatePair(audioEvent, entity, observation, now, options)

            if not accepted then
                if evaluation == "outside_time_window" then
                    cross.Statistics.RejectedByTime =
                        cross.Statistics.RejectedByTime + 1
                elseif evaluation == "outside_spatial_window" then
                    cross.Statistics.RejectedByDistance =
                        cross.Statistics.RejectedByDistance + 1
                end
                return false, evaluation
            end

            local pairKey = evaluation.SoundEventID .. ":" .. evaluation.EntityIndex
            if cross.Associations[pairKey] then
                cross.Statistics.DuplicatePairs =
                    cross.Statistics.DuplicatePairs + 1
                return false, "duplicate_pair"
            end

            local claimID, eventID = BuildIdentifiers(audioEvent, entity)
            local category = evaluation.AudioCategory
            local claimCreated, claim = Knowledge.CreateClaim(
                bot,
                claimID,
                entity,
                "temporally_near_heard_sound",
                category,
                {
                    Source = "cross_modal_perception",
                    Category = "cross_modal",
                    Description = "The entity was visually observed near the location of a recently heard sound. This is a correlation, not proof that the entity caused the sound.",
                    PriorConfidence = 0.5,
                    PriorWeight = 0.25,
                    ExpiresIn = math.max(tonumber(CONFIG.CrossModalClaimLifetime) or 12, 1),
                    Tags = {"cross_modal", "audio", "visual", category}
                }
            )

            if not claimCreated or not istable(claim) then
                cross.Statistics.SubmissionFailures =
                    cross.Statistics.SubmissionFailures + 1
                return false, "claim_creation_failed"
            end

            local details
            if evaluation.ExactSourceMatch then
                details = "The sound event's emitting entity was also visually observed. This establishes source-entity correspondence, not the entity's intent or action."
            else
                details = string.format(
                    "A %s sound was heard and this entity was visually observed %.0f units from the reported sound position, %.2f seconds apart. Causation is unknown.",
                    category,
                    evaluation.SpatialDistance,
                    evaluation.TimeDifference
                )
            end

            local evidenceAccepted, evidenceResult = Evidence.Submit(
                bot,
                claimID,
                eventID,
                "supports",
                {
                    Source = "cross_modal",
                    Strength = evaluation.ExactSourceMatch and 0.72 or 0.48,
                    Weight = evaluation.ExactSourceMatch and 0.8 or 0.45,
                    Details = details,
                    Reference = entity,
                    ExpiresIn = math.max(tonumber(CONFIG.CrossModalEvidenceLifetime) or 10, 1),
                    Metadata = {
                        AudioCategory = category,
                        SoundEventID = evaluation.SoundEventID,
                        EntityIndex = evaluation.EntityIndex,
                        ExactSourceMatch = evaluation.ExactSourceMatch,
                        SpatialDistance = evaluation.SpatialDistance,
                        TimeDifference = evaluation.TimeDifference,
                        AudioPosition = evaluation.AudioPosition,
                        VisualPosition = evaluation.VisualPosition
                    }
                }
            )

            if not evidenceAccepted then
                Knowledge.ForgetClaim(bot, claimID)
                cross.Statistics.SubmissionFailures =
                    cross.Statistics.SubmissionFailures + 1
                return false, "evidence_rejected:" .. tostring(evidenceResult)
            end

            cross.Associations[pairKey] = {
                ClaimID = claimID,
                EventID = eventID,
                SoundEventID = evaluation.SoundEventID,
                Entity = entity,
                EntityIndex = evaluation.EntityIndex,
                AudioCategory = category,
                ExactSourceMatch = evaluation.ExactSourceMatch,
                SpatialDistance = evaluation.SpatialDistance,
                TimeDifference = evaluation.TimeDifference,
                CreatedAt = now
            }

            local memoryWritten = Memory.SetFact(
                bot,
                "cross_modal",
                "last_association",
                {
                    ClaimID = claimID,
                    SoundEventID = evaluation.SoundEventID,
                    EntityIndex = evaluation.EntityIndex,
                    AudioCategory = category,
                    ExactSourceMatch = evaluation.ExactSourceMatch,
                    SpatialDistance = evaluation.SpatialDistance,
                    TimeDifference = evaluation.TimeDifference,
                    CreatedAt = now
                },
                {
                    Source = "cross_modal",
                    Confidence = evaluation.ExactSourceMatch and 0.72 or 0.48,
                    TTL = math.max(tonumber(CONFIG.CrossModalAssociationLifetime) or 15, 1)
                }
            )

            if not memoryWritten then
                cross.Statistics.MemoryWriteFailures =
                    cross.Statistics.MemoryWriteFailures + 1
            end

            cross.Statistics.AssociationsCreated =
                cross.Statistics.AssociationsCreated + 1

            if evaluation.ExactSourceMatch then
                cross.Statistics.ExactSourceMatches =
                    cross.Statistics.ExactSourceMatches + 1
            else
                cross.Statistics.SpatialMatches =
                    cross.Statistics.SpatialMatches + 1
            end

            return true, cross.Associations[pairKey]
        end

        function API.ProcessBot(bot, state, now)
            if CONFIG.CrossModalEnabled == false or
                not IsValid(bot) or not istable(state) then
                return 0
            end
            if framework.IsFaked(bot) or not bot:Alive() then
                return 0
            end

            local audio = state.audioPerception
            local visual = state.visualEvidence
            local perception = state.perception
            if not istable(audio) or not istable(audio.RecentEvents) or
                not istable(visual) or not istable(visual.Contacts) or
                not istable(perception) or not istable(perception.VisibleEntities) then
                return 0
            end

            local cross = API.EnsureState(bot, state)
            if not cross then return 0 end

            now = tonumber(now) or CurTime()
            API.Prune(bot, state, now)

            local audioCount = #audio.RecentEvents
            local visibleCount = #perception.VisibleEntities
            if audioCount == 0 or visibleCount == 0 then
                cross.NextAudioIndex = 1
                cross.NextVisibleIndex = 1
                return 0
            end

            local maximumEvaluations = math.floor(Clamp(
                CONFIG.CrossModalMaxAssociationsPerThink, 1, 64
            ))
            local maximumChecks = math.floor(Clamp(
                CONFIG.CrossModalMaxPairChecksPerThink or 96, 1, 512
            ))
            local processed = 0
            local checked = 0
            local timeWindow = math.max(
                tonumber(CONFIG.CrossModalMaxTimeDifference) or 2.5, 0
            )
            local retryMovement = math.max(
                tonumber(CONFIG.CrossModalPairRetryMovement) or 64, 0
            )

            -- Round-robin candidate traversal prevents early cached pairs from
            -- monopolizing the per-Think budget and starving later observations.
            local audioIndex = math.floor(Clamp(
                cross.NextAudioIndex or 1, 1, audioCount
            ))
            local visibleIndex = math.floor(Clamp(
                cross.NextVisibleIndex or 1, 1, visibleCount
            ))

            while checked < maximumChecks and processed < maximumEvaluations do
                local audioEvent = audio.RecentEvents[audioIndex]
                local observation = perception.VisibleEntities[visibleIndex]

                visibleIndex = visibleIndex + 1
                if visibleIndex > visibleCount then
                    visibleIndex = 1
                    audioIndex = audioIndex + 1
                    if audioIndex > audioCount then
                        audioIndex = 1
                    end
                end

                cross.NextAudioIndex = audioIndex
                cross.NextVisibleIndex = visibleIndex
                checked = checked + 1

                if not istable(audioEvent) or not istable(observation) then
                    continue
                end

                local eventAt = tonumber(audioEvent.CreatedAt) or 0
                if eventAt <= 0 or now - eventAt > timeWindow then
                    continue
                end

                local entity = observation.Entity
                if not IsValid(entity) or entity == bot then
                    continue
                end

                local contact = visual.Contacts[entity]
                if not istable(contact) then
                    continue
                end

                local visibleAt = tonumber(contact.LastVisibleAt)
                if not visibleAt or math.abs(eventAt - visibleAt) > timeWindow then
                    continue
                end

                local pairKey = API.GetPairCacheKey(audioEvent, entity)
                local cached = pairKey and cross.EvaluatedPairs[pairKey] or nil

                if cached and not API.ShouldReevaluateCachedPair(
                    cached,
                    observation,
                    retryMovement
                ) then
                    cross.Statistics.PairCacheSkips =
                        cross.Statistics.PairCacheSkips + 1
                    continue
                end

                if cached then
                    cross.EvaluatedPairs[pairKey] = nil
                    cross.Statistics.PairCacheRetries =
                        cross.Statistics.PairCacheRetries + 1
                end

                processed = processed + 1
                local associated, reason = API.TryAssociate(
                    bot,
                    state,
                    audioEvent,
                    entity,
                    observation,
                    now,
                    {VisibleAt = visibleAt}
                )

                if pairKey then
                    local outcome
                    if associated or reason == "duplicate_pair" then
                        outcome = "associated"
                    elseif reason == "outside_spatial_window" then
                        outcome = "spatial_reject"
                    end

                    if outcome then
                        cross.EvaluatedPairs[pairKey] = {
                            Outcome = outcome,
                            Position = CopyVector(observation.Position),
                            EvaluatedAt = now
                        }
                    end
                end
            end

            return processed
        end

        function API.GetStatus(bot)
            local cross = API.GetState(bot)
            if not cross then return nil end
            return {
                Version = API.Version,
                Enabled = CONFIG.CrossModalEnabled ~= false,
                AssociationCount = CountEntries(cross.Associations),
                PairCacheCount = CountEntries(cross.EvaluatedPairs),
                Statistics = table.Copy(cross.Statistics)
            }
        end

        self.OnBotCreated = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotSpawn = function(module, bot, state)
            state.crossModal = API.CreateState()
        end

        self.OnBotDeath = function(module, bot, state)
            if istable(state) then state.crossModal = API.CreateState() end
        end

        self.OnBotRagdollStart = function(module, bot, state)
            if istable(state) then state.crossModal = API.CreateState() end
        end

        self.OnBotRoundInactive = function(module, bot, state)
            if istable(state) then state.crossModal = API.CreateState() end
        end

        self.OnBotThink = function(module, bot, state)
            API.ProcessBot(bot, state, CurTime())
        end

        concommand.Add("zcity_ai_cross_modal", function(ply)
            if not framework.IsAuthorized(ply) then return end
            Log("========== CROSS-MODAL PERCEPTION ==========")
            Log("Enabled: " .. tostring(CONFIG.CrossModalEnabled ~= false))
            local bots = 0
            for bot in pairs(framework.Bots) do
                if not IsValid(bot) then continue end
                bots = bots + 1
                local status = API.GetStatus(bot)
                local stats = status.Statistics
                Log("Bot: " .. bot:Nick())
                Log("Associations: " .. status.AssociationCount)
                Log(string.format(
                    "Pairs: %d | created: %d | exact-source: %d | spatial: %d",
                    stats.PairsEvaluated,
                    stats.AssociationsCreated,
                    stats.ExactSourceMatches,
                    stats.SpatialMatches
                ))
                Log(string.format(
                    "Rejected time: %d | distance: %d | duplicates: %d | failures: %d",
                    stats.RejectedByTime,
                    stats.RejectedByDistance,
                    stats.DuplicatePairs,
                    stats.SubmissionFailures
                ))
                Log(string.format(
                    "Pair cache: %d | skips: %d | retries: %d | pruned: %d | evicted: %d",
                    status.PairCacheCount,
                    stats.PairCacheSkips,
                    stats.PairCacheRetries,
                    stats.PairCachePruned,
                    stats.PairCacheEvictions
                ))
                Log("-------------------------------------------")
            end
            Log("Managed bots: " .. bots)
            Log("============================================")
        end)

        concommand.Add("zcity_ai_cross_modal_test", function(ply)
            if not framework.IsAuthorized(ply) then return end
            Log("========== CROSS-MODAL TEST ==========")
            local checks, passed, failed = 0, 0, 0
            local function Check(name, condition, detail)
                checks = checks + 1
                if condition then
                    passed = passed + 1
                    Log("[PASS] " .. name .. " - " .. tostring(detail or ""))
                else
                    failed = failed + 1
                    Log("[FAIL] " .. name .. " - " .. tostring(detail or ""))
                end
            end

            local testEntity
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    testEntity = bot
                    break
                end
            end

            if not IsValid(testEntity) then
                Check("Managed entity available for synthetic evaluation", false, "No managed bots")
                Log(string.format("Checks: %d | passed: %d | failed: %d", checks, passed, failed))
                Log("=====================================")
                return
            end

            local audioEvent = {
                EventID = "cross_modal_test_sound",
                Category = "weapon",
                CreatedAt = 100,
                Position = Vector(0, 0, 0),
                SourceEntityIndex = 0
            }
            local observation = {
                Position = Vector(120, 0, 0),
                ObservedAt = 100.5,
                Type = "player"
            }

            local ok, result = API.EvaluatePair(
                audioEvent, testEntity, observation, 101,
                {MaxTimeDifference = 2.5, MaxSpatialDistance = 350}
            )
            Check("Nearby sound and visual observation correlate", ok, ok and "within spatial and temporal limits" or result)

            Check("Spatial distance is measured", ok and math.abs(result.SpatialDistance - 120) < 0.01,
                ok and result.SpatialDistance or "no evaluation")

            Check("Temporal difference is measured", ok and math.abs(result.TimeDifference - 0.5) < 0.01,
                ok and result.TimeDifference or "no evaluation")

            local farObservation = table.Copy(observation)
            farObservation.Position = Vector(900, 0, 0)
            local farOK, farReason = API.EvaluatePair(
                audioEvent, testEntity, farObservation, 101,
                {MaxTimeDifference = 2.5, MaxSpatialDistance = 350}
            )
            Check("Distant entity is rejected", not farOK and farReason == "outside_spatial_window", farReason)

            local lateObservation = table.Copy(observation)
            lateObservation.ObservedAt = 105
            local lateOK, lateReason = API.EvaluatePair(
                audioEvent, testEntity, lateObservation, 105,
                {MaxTimeDifference = 2.5, MaxSpatialDistance = 350}
            )
            Check("Unrelated later observation is rejected", not lateOK and lateReason == "outside_time_window", lateReason)

            local exactEvent = table.Copy(audioEvent)
            exactEvent.SourceEntityIndex = testEntity:EntIndex()
            local exactOK, exactResult = API.EvaluatePair(
                exactEvent, testEntity, farObservation, 101,
                {MaxTimeDifference = 2.5, MaxSpatialDistance = 350}
            )
            Check("Exact source correspondence can bypass spatial proximity", exactOK and exactResult.ExactSourceMatch,
                exactOK and tostring(exactResult.ExactSourceMatch) or exactResult)

            local noPosition = table.Copy(observation)
            noPosition.Position = nil
            local noPositionOK, noPositionReason = API.EvaluatePair(
                audioEvent, testEntity, noPosition, 101
            )
            Check("Missing position is rejected", not noPositionOK and noPositionReason == "missing_position", noPositionReason)

            local noTime = table.Copy(observation)
            noTime.ObservedAt = nil
            local noTimeOK, noTimeReason = API.EvaluatePair(
                audioEvent, testEntity, noTime, 101
            )
            Check("Missing timestamp is rejected", not noTimeOK and noTimeReason == "missing_timestamp", noTimeReason)

            local cacheKeyA = API.GetPairCacheKey(audioEvent, testEntity)
            local cacheKeyB = API.GetPairCacheKey(audioEvent, testEntity)
            Check(
                "Pair cache key is stable for an event/entity pair",
                isstring(cacheKeyA) and cacheKeyA == cacheKeyB,
                tostring(cacheKeyA)
            )

            local cachedAssociation = {
                Outcome = "associated",
                Position = Vector(0, 0, 0)
            }
            Check(
                "Previously associated pair is skipped",
                not API.ShouldReevaluateCachedPair(cachedAssociation, observation, 64),
                "accepted associations remain cached for the event lifetime"
            )

            local cachedRejection = {
                Outcome = "spatial_reject",
                Position = Vector(900, 0, 0)
            }
            local smallMovement = table.Copy(observation)
            smallMovement.Position = Vector(930, 0, 0)
            Check(
                "Small movement does not trigger a retry",
                not API.ShouldReevaluateCachedPair(cachedRejection, smallMovement, 64),
                "movement below retry threshold"
            )

            local largeMovement = table.Copy(observation)
            largeMovement.Position = Vector(820, 0, 0)
            Check(
                "Meaningful movement retries a spatial rejection",
                API.ShouldReevaluateCachedPair(cachedRejection, largeMovement, 64),
                "movement exceeded retry threshold"
            )

            Check("Cross-modal evidence source registered", Evidence.GetSource("cross_modal") ~= nil,
                Evidence.GetSource("cross_modal") and "source available" or "missing")

            local managed = 0
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    managed = managed + 1
                    Check("Per-bot cross-modal state exists", API.GetState(bot) ~= nil, bot:Nick())
                end
            end

            Log(string.format("Checks: %d | passed: %d | failed: %d", checks, passed, failed))
            Log("=====================================")
        end)

        Log("Initialized. Spatial-temporal association is enabled.")
        Log("Per-bot pair caching and round-robin candidate scanning are enabled.")
        return true
    end
})
