--[[
    ZCAI - Cross-Modal Perception
    Version: 1.0.0

    Responsibilities:
      - Compare each bot's recent audio observations with its own visible entities
      - Detect conservative spatial and temporal correlations
      - Preserve the distinction between hearing and seeing
      - Record associations as uncertain knowledge with cross-modal evidence
      - Prevent repeated associations for the same sound/entity pair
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
        API.Version = "1.0.0"
        API.Schema = 1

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
                LastPruneAt = 0,
                Statistics = {
                    PairsEvaluated = 0,
                    AssociationsCreated = 0,
                    ExactSourceMatches = 0,
                    SpatialMatches = 0,
                    RejectedByTime = 0,
                    RejectedByDistance = 0,
                    DuplicatePairs = 0,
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
            local lifetime = math.max(
                tonumber(CONFIG.CrossModalAssociationLifetime) or 15, 1
            )
            for key, record in pairs(cross.Associations) do
                if not istable(record) or
                    now - (tonumber(record.CreatedAt) or 0) > lifetime then
                    cross.Associations[key] = nil
                    removed = removed + 1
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

            now = tonumber(now) or CurTime()
            API.Prune(bot, state, now)

            local maximum = math.floor(Clamp(
                CONFIG.CrossModalMaxAssociationsPerThink, 1, 64
            ))
            local processed = 0
            local timeWindow = math.max(
                tonumber(CONFIG.CrossModalMaxTimeDifference) or 2.5, 0
            )

            for _, audioEvent in ipairs(audio.RecentEvents) do
                if processed >= maximum then break end
                if not istable(audioEvent) then continue end

                local eventAt = tonumber(audioEvent.CreatedAt) or 0
                if eventAt <= 0 or now - eventAt > timeWindow then continue end

                for _, observation in ipairs(perception.VisibleEntities) do
                    if processed >= maximum then break end
                    if not istable(observation) then continue end

                    local entity = observation.Entity
                    if not IsValid(entity) or entity == bot then continue end

                    local contact = visual.Contacts[entity]
                    if not istable(contact) then continue end

                    local visibleAt = tonumber(contact.LastVisibleAt)
                    if not visibleAt or math.abs(eventAt - visibleAt) > timeWindow then
                        continue
                    end

                    processed = processed + 1
                    API.TryAssociate(
                        bot, state, audioEvent, entity, observation, now,
                        {VisibleAt = visibleAt}
                    )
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
        return true
    end
})
