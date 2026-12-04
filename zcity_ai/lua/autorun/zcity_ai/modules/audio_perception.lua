--[[
    ZCAI - Generic Audio Perception
    Version: 1.0.0

    Responsibilities:
      - Capture spatial sound events through EntityEmitSound
      - Maintain a bounded, short-lived server sound-event queue
      - Evaluate each event independently for each managed bot
      - Estimate sound direction and relative hearing distance
      - Apply a conservative obstruction penalty
      - Store recent audio observations in per-bot memory
      - Create generic audio claims and submit audio evidence
      - Expose diagnostics and a synthetic end-to-end self-test

    Important limitations:
      - Sound range is an estimate, not the engine's exact attenuation model.
      - A sound's emitting entity is provenance, not proof of an actor's intent.
      - A weapon sound does not identify who fired the weapon.
      - Sound names are heuristically classified; unknown names remain "other".
      - Server-side event capture cannot reproduce client-side acoustic mixing.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("audio_perception", {

    Priority = 49,

    Dependencies = {
        "bot_management",
        "memory",
        "knowledge",
        "evidence"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        local Memory = framework.Memory

        local Knowledge = framework.Knowledge

        local Evidence = framework.Evidence

        --------------------------------------------------
        -- DEPENDENCY VALIDATION
        --------------------------------------------------

        if not istable(Memory) or
            not isfunction(Memory.SetFact) or
            not isfunction(Memory.GetFact) or
            not isfunction(Memory.ForgetFact) then

            framework.Log(
                "[AUDIO] Generic memory API unavailable."
            )

            return false
        end

        if not istable(Knowledge) or
            not isfunction(Knowledge.CreateClaim) or
            not isfunction(Knowledge.GetClaim) or
            not isfunction(Knowledge.ForgetClaim) then

            framework.Log(
                "[AUDIO] Generic knowledge API unavailable."
            )

            return false
        end

        if not istable(Evidence) or
            not isfunction(Evidence.Submit) or
            not isfunction(Evidence.Withdraw) or
            not isfunction(Evidence.GetSource) then

            framework.Log(
                "[AUDIO] Generic evidence API unavailable."
            )

            return false
        end

        if not hook or not isfunction(hook.Add) then

            framework.Log(
                "[AUDIO] EntityEmitSound hook API unavailable."
            )

            return false
        end

        --------------------------------------------------
        -- CONFIGURATION DEFAULTS
        --------------------------------------------------

        local function SetDefault(key, value)

            if CONFIG[key] == nil then
                CONFIG[key] = value
            end
        end

        SetDefault("AudioPerceptionEnabled", true)
        SetDefault("AudioPerceptionMaxEvents", 512)
        SetDefault("AudioPerceptionMaxEventsPerThink", 32)
        SetDefault("AudioPerceptionEventLifetime", 2.5)
        SetDefault("AudioPerceptionMinSoundLevel", 48)
        SetDefault("AudioPerceptionMinVolume", 0.03)
        SetDefault("AudioPerceptionReferenceSoundLevel", 75)
        SetDefault("AudioPerceptionReferenceDistance", 1800)
        SetDefault("AudioPerceptionMinDistance", 180)
        SetDefault("AudioPerceptionMaxDistance", 7000)
        SetDefault("AudioPerceptionOccludedDistanceMultiplier", 0.55)
        SetDefault("AudioPerceptionOccludedConfidenceMultiplier", 0.65)
        SetDefault("AudioPerceptionDeduplicationWindow", 0.12)
        SetDefault("AudioPerceptionClaimLifetime", 20)
        SetDefault("AudioPerceptionEvidenceLifetime", 12)
        SetDefault("AudioPerceptionMemoryLifetime", 15)
        SetDefault("AudioPerceptionTraceOcclusion", true)

        --------------------------------------------------
        -- LOGGING AND BASIC HELPERS
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[AUDIO] " .. tostring(message)
            )
        end

        local function Clamp(value, minimum, maximum)

            return math.Clamp(
                tonumber(value) or minimum,
                minimum,
                maximum
            )
        end

        local function CopyVector(position)

            if not isvector(position) then
                return nil
            end

            return Vector(
                position.x,
                position.y,
                position.z
            )
        end

        local function CountEntries(input)

            local count = 0

            if not istable(input) then
                return count
            end

            for _ in pairs(input) do
                count = count + 1
            end

            return count
        end

        local function NormalizeSoundName(value)

            if not isstring(value) then
                return ""
            end

            value = string.Trim(value)
            value = string.lower(value)
            value = string.gsub(value, "\\", "/")

            if #value > 160 then
                value = string.sub(value, 1, 160)
            end

            return value
        end

        local function ContainsAny(value, fragments)

            for _, fragment in ipairs(fragments) do

                if string.find(
                    value,
                    fragment,
                    1,
                    true
                ) then

                    return true
                end
            end

            return false
        end

        --------------------------------------------------
        -- SOUND NAME CLASSIFICATION
        --------------------------------------------------

        local function ClassifySound(soundName)

            local name = NormalizeSoundName(soundName)

            if name == "" then
                return "other", 0.35
            end

            if ContainsAny(name, {
                "explosion",
                "explode",
                "grenade",
                "rocket",
                "detonate",
                "c4_"
            }) then

                return "explosion", 0.88
            end

            if ContainsAny(name, {
                "weapon",
                "weapons/",
                "gun",
                "rifle",
                "pistol",
                "shotgun",
                "smg",
                "ak47",
                "ak74",
                "m4a1",
                "ar2",
                "357",
                "gunfire",
                "gun_fire",
                "bullet",
                "fire1",
                "fire_"
            }) then

                return "weapon", 0.86
            end

            if ContainsAny(name, {
                "footstep",
                "footsteps",
                "step_",
                "steps/",
                "player/foot",
                "land",
                "jump"
            }) then

                return "movement", 0.84
            end

            if ContainsAny(name, {
                "door",
                "doors/",
                "hinge",
                "lock",
                "unlock",
                "open_door",
                "close_door"
            }) then

                return "door", 0.82
            end

            if ContainsAny(name, {
                "vehicle",
                "vehicles/",
                "engine",
                "car_",
                "truck",
                "motor"
            }) then

                return "vehicle", 0.80
            end

            if ContainsAny(name, {
                "glass",
                "break",
                "impact",
                "ricochet",
                "bullet_hit",
                "physics/",
                "metal_hit",
                "flesh_impact"
            }) then

                return "impact", 0.78
            end

            if ContainsAny(name, {
                "vo/",
                "/vo/",
                "voice",
                "pain",
                "scream",
                "npc/",
                "announcer"
            }) then

                return "voice", 0.72
            end

            return "other", 0.42
        end

        --------------------------------------------------
        -- EVENT IDENTIFIERS
        --------------------------------------------------

        local function SanitizeIdentifier(value)

            value = tostring(value or "")
            value = string.gsub(value, "[^%w_%-]", "_")

            if #value > 72 then
                value = string.sub(value, 1, 72)
            end

            if value == "" then
                return nil
            end

            return value
        end

        local function BuildClaimID(eventID)

            local safeID =
                SanitizeIdentifier(eventID)

            if not safeID then
                return nil
            end

            return "audio_heard_" .. safeID
        end

        --------------------------------------------------
        -- STATE AND STATISTICS
        --------------------------------------------------

        local function CreateStatistics()

            return {

                EventsProcessed = 0,

                EventsHeard = 0,

                RejectedOutOfRange = 0,

                RejectedByOcclusion = 0,

                OccludedEvents = 0,

                IgnoredSelfSounds = 0,

                DuplicateEvents = 0,

                ClaimsCreated = 0,

                EvidenceAccepted = 0,

                SubmissionFailures = 0,

                MemoryWriteFailures = 0,

                QueueOverflows = 0,

                ExpiredQueueEvents = 0,

                LastEventID = nil,

                LastCategory = nil,

                LastSoundName = nil,

                LastDistance = nil,

                LastEstimatedRange = nil,

                LastDirection = nil,

                LastOccluded = false,

                LastSeenAt = 0
            }
        end

        local API = {}

        API.Version = "1.0.0"

        API.SchemaVersion = 1

        API.Events = {}

        API.NextEventID = 0

        API.TestSerial = 0

        API.GlobalStatistics = {

            EventsCaptured = 0,

            EventsIgnored = 0,

            EventsIgnoredByFlags = 0,

            EventsIgnoredByLevel = 0,

            EventsIgnoredByVolume = 0,

            EventsIgnoredByPosition = 0,

            EventsIgnoredDelayed = 0,

            EventsDropped = 0
        }

        function API.CreateState()

            return {

                Schema = API.SchemaVersion,

                LastEventID = API.NextEventID,

                SeenEventIDs = {},

                DedupeEvents = {},

                RecentEvents = {},

                LastDedupePrune = 0,

                Statistics = CreateStatistics()
            }
        end

        function API.EnsureState(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not istable(state.audioPerception) or
                state.audioPerception.Schema ~= API.SchemaVersion then

                state.audioPerception =
                    API.CreateState()
            end

            local audio =
                state.audioPerception

            audio.SeenEventIDs =
                audio.SeenEventIDs or {}

            audio.DedupeEvents =
                audio.DedupeEvents or {}

            audio.RecentEvents =
                audio.RecentEvents or {}

            audio.Statistics =
                audio.Statistics or CreateStatistics()

            audio.LastEventID =
                tonumber(audio.LastEventID) or API.NextEventID

            return audio
        end

        function API.GetState(bot)

            if not IsValid(bot) or
                not isfunction(framework.GetBotState) then

                return nil
            end

            local state =
                framework.GetBotState(bot)

            if not state then
                return nil
            end

            return API.EnsureState(
                bot,
                state
            )
        end

        function API.ResetState(bot, state)

            if not IsValid(bot) then
                return false
            end

            state = state or framework.GetBotState(bot)

            if not state then
                return false
            end

            local audio =
                API.EnsureState(bot, state)

            if not audio then
                return false
            end

            audio.LastEventID = API.NextEventID

            audio.SeenEventIDs = {}

            audio.DedupeEvents = {}

            audio.RecentEvents = {}

            return true
        end

        --------------------------------------------------
        -- ESTIMATED AUDIBLE RANGE
        --
        -- SoundLevel is logarithmic. This calculation uses
        -- a configurable reference level and distance to
        -- provide a useful relative estimate. It is not a
        -- reproduction of the Source engine's attenuation.
        --------------------------------------------------

        function API.EstimateAudibleRange(
            soundLevel,
            volume
        )
            local referenceLevel = Clamp(
                CONFIG.AudioPerceptionReferenceSoundLevel,
                1,
                180
            )

            local referenceDistance = Clamp(
                CONFIG.AudioPerceptionReferenceDistance,
                32,
                32768
            )

            local minimumDistance = Clamp(
                CONFIG.AudioPerceptionMinDistance,
                32,
                32768
            )

            local maximumDistance = Clamp(
                CONFIG.AudioPerceptionMaxDistance,
                minimumDistance,
                65536
            )

            local level =
                Clamp(soundLevel, 0, 511)

            local normalizedVolume =
                Clamp(volume, 0, 1)

            local levelScale =
                10 ^ ((level - referenceLevel) / 20)

            local volumeScale =
                math.sqrt(normalizedVolume)

            local estimatedRange =
                referenceDistance *
                levelScale *
                volumeScale

            return math.Clamp(
                estimatedRange,
                minimumDistance,
                maximumDistance
            )
        end

        --------------------------------------------------
        -- EMITTER OWNERSHIP CHECK
        --
        -- Ownership is used only to ignore a bot's own
        -- sounds. It is never used to attribute a sound
        -- event to an actor in knowledge.
        --------------------------------------------------

        local function IsEmitterOwnedByBot(entity, bot)

            if not IsValid(entity) then
                return false
            end

            if entity == bot then
                return true
            end

            if isfunction(entity.GetOwner) then

                local success, owner = pcall(
                    entity.GetOwner,
                    entity
                )

                if success and owner == bot then
                    return true
                end
            end

            if isfunction(entity.GetParent) then

                local success, parent = pcall(
                    entity.GetParent,
                    entity
                )

                if success and parent == bot then
                    return true
                end
            end

            return false
        end

        --------------------------------------------------
        -- DIRECTION ESTIMATION
        --------------------------------------------------

        local function GetRelativeDirection(
            bot,
            direction
        )
            if not IsValid(bot) or
                not isvector(direction) then

                return "unknown"
            end

            local horizontalDirection = Vector(
                direction.x,
                direction.y,
                0
            )

            if horizontalDirection:LengthSqr() <= 0.0001 then

                if direction.z > 0 then
                    return "above"
                end

                if direction.z < 0 then
                    return "below"
                end

                return "unknown"
            end

            horizontalDirection:Normalize()

            local angles =
                bot:EyeAngles()

            local forward =
                angles:Forward()

            local right =
                angles:Right()

            forward = Vector(
                forward.x,
                forward.y,
                0
            )

            right = Vector(
                right.x,
                right.y,
                0
            )

            if forward:LengthSqr() > 0.0001 then
                forward:Normalize()
            end

            if right:LengthSqr() > 0.0001 then
                right:Normalize()
            end

            local forwardDot =
                forward:Dot(horizontalDirection)

            local rightDot =
                right:Dot(horizontalDirection)

            if forwardDot >= 0.55 then

                if rightDot >= 0.55 then
                    return "front_right"
                end

                if rightDot <= -0.55 then
                    return "front_left"
                end

                return "front"
            end

            if forwardDot <= -0.55 then

                if rightDot >= 0.55 then
                    return "back_right"
                end

                if rightDot <= -0.55 then
                    return "back_left"
                end

                return "back"
            end

            if rightDot > 0 then
                return "right"
            end

            return "left"
        end

        --------------------------------------------------
        -- OCCLUSION ESTIMATION
        --------------------------------------------------

        local function IsOccluded(
            bot,
            eyePosition,
            targetPosition,
            sourceEntity
        )
            if CONFIG.AudioPerceptionTraceOcclusion == false or
                not util or
                not isfunction(util.TraceLine) then

                return false
            end

            local filter = { bot }

            local filterSet = {
                [bot] = true
            }

            local function AddFilterEntity(entity)

                if not IsValid(entity) or filterSet[entity] then
                    return
                end

                filterSet[entity] = true

                filter[#filter + 1] = entity
            end

            AddFilterEntity(sourceEntity)

            -- A weapon is often the sound emitter while its owner
            -- supplies the actual position. Do not let the owner
            -- become a false obstruction at the sound origin.

            if IsValid(sourceEntity) then

                if isfunction(sourceEntity.GetOwner) then

                    local success, owner = pcall(
                        sourceEntity.GetOwner,
                        sourceEntity
                    )

                    if success then
                        AddFilterEntity(owner)
                    end
                end

                if isfunction(sourceEntity.GetParent) then

                    local success, parent = pcall(
                        sourceEntity.GetParent,
                        sourceEntity
                    )

                    if success then
                        AddFilterEntity(parent)
                    end
                end
            end

            local success, trace = pcall(function()

                return util.TraceLine({

                    start = eyePosition,

                    endpos = targetPosition,

                    filter = filter,

                    mask = MASK_SOLID
                })
            end)

            if not success or not istable(trace) then
                return false
            end

            return trace.Hit == true
        end

        --------------------------------------------------
        -- EVALUATE ONE SOUND FOR ONE BOT
        --------------------------------------------------

        function API.EvaluateEvent(
            bot,
            event,
            options
        )
            options = istable(options) and options or {}

            if not IsValid(bot) or
                not istable(event) or
                not isvector(event.Position) then

                return false, "invalid_event"
            end

            local sourceEntity =
                IsValid(event.SourceEntity) and
                event.SourceEntity or
                nil

            if IsEmitterOwnedByBot(sourceEntity, bot) then
                return false, "self_source"
            end

            local eyePosition =
                bot:EyePos()

            if not isvector(eyePosition) then
                eyePosition = bot:GetPos()
            end

            if not isvector(eyePosition) then
                return false, "missing_listener_position"
            end

            local offset =
                event.Position - eyePosition

            local distance =
                offset:Length()

            if distance <= 0.01 then
                return false, "zero_distance"
            end

            local direction =
                offset / distance

            local estimatedRange =
                API.EstimateAudibleRange(
                    event.SoundLevel,
                    event.Volume
                )

            -- Reject clearly distant sounds before tracing. This keeps
            -- the global event queue inexpensive when many unrelated
            -- sounds are emitted around the map.

            if distance > estimatedRange then
                return false, "out_of_range", {
                    Distance = distance,
                    EstimatedRange = estimatedRange,
                    EffectiveRange = estimatedRange,
                    Occluded = false
                }
            end

            local occluded = false

            if options.SkipOcclusion ~= true then

                occluded = IsOccluded(
                    bot,
                    eyePosition,
                    event.Position,
                    sourceEntity
                )
            end

            local effectiveRange =
                estimatedRange

            if occluded then

                effectiveRange =
                    effectiveRange *
                    Clamp(
                        CONFIG.AudioPerceptionOccludedDistanceMultiplier,
                        0.1,
                        1
                    )
            end

            if distance > effectiveRange then
                return false, "out_of_range", {
                    Distance = distance,
                    EstimatedRange = estimatedRange,
                    EffectiveRange = effectiveRange,
                    Occluded = occluded
                }
            end

            local proximity =
                1 - math.Clamp(
                    distance / math.max(effectiveRange, 1),
                    0,
                    1
                )

            local confidence =
                0.30 + proximity * 0.65

            local categoryConfidence =
                Clamp(
                    event.CategoryConfidence or 0.55,
                    0.1,
                    1
                )

            confidence =
                confidence *
                (0.75 + categoryConfidence * 0.25)

            if occluded then

                confidence =
                    confidence *
                    Clamp(
                        CONFIG.AudioPerceptionOccludedConfidenceMultiplier,
                        0.1,
                        1
                    )
            end

            confidence = Clamp(
                confidence,
                0.05,
                0.98
            )

            return true, {

                Distance = distance,

                EstimatedRange = estimatedRange,

                EffectiveRange = effectiveRange,

                Direction = CopyVector(direction),

                RelativeDirection =
                    GetRelativeDirection(
                        bot,
                        direction
                    ),

                Occluded = occluded,

                Confidence = confidence,

                CategoryConfidence = categoryConfidence,

                EyePosition = CopyVector(eyePosition)
            }
        end

        --------------------------------------------------
        -- DEDUPLICATION KEYS
        --------------------------------------------------

        local function BuildSpatialDedupeKey(event)

            local sourceIndex =
                tonumber(event.SourceIndex) or 0

            local position =
                event.Position

            local soundName =
                NormalizeSoundName(event.SoundName)

            local cellSize = 128

            return string.format(
                "%d:%s:%d:%d:%d",
                sourceIndex,
                soundName,
                math.floor(position.x / cellSize),
                math.floor(position.y / cellSize),
                math.floor(position.z / cellSize)
            )
        end

        local function PruneBotEventState(audio, now)

            if now - (audio.LastDedupePrune or 0) < 1 then
                return
            end

            audio.LastDedupePrune = now

            for eventID, timestamp in pairs(audio.SeenEventIDs) do

                if now - (tonumber(timestamp) or 0) > 15 then
                    audio.SeenEventIDs[eventID] = nil
                end
            end

            for key, timestamp in pairs(audio.DedupeEvents) do

                if now - (tonumber(timestamp) or 0) > 3 then
                    audio.DedupeEvents[key] = nil
                end
            end
        end

        --------------------------------------------------
        -- PROCESS AND STORE A HEARD SOUND EVENT
        --------------------------------------------------

        function API.ProcessEvent(
            bot,
            state,
            event,
            now,
            options
        )
            if not IsValid(bot) or
                not istable(event) then

                return false, "invalid_arguments"
            end

            state = state or framework.GetBotState(bot)

            local audio =
                API.EnsureState(
                    bot,
                    state
                )

            if not audio then
                return false, "invalid_bot_state"
            end

            options = istable(options) and options or {}

            now = tonumber(now) or CurTime()

            local eventID =
                SanitizeIdentifier(event.ID)

            if not eventID then
                return false, "invalid_event_id"
            end

            PruneBotEventState(
                audio,
                now
            )

            if audio.SeenEventIDs[eventID] then

                audio.Statistics.DuplicateEvents =
                    audio.Statistics.DuplicateEvents + 1

                return false, "duplicate_event"
            end

            audio.SeenEventIDs[eventID] = now

            audio.Statistics.EventsProcessed =
                audio.Statistics.EventsProcessed + 1

            local accepted, evaluation, extra =
                API.EvaluateEvent(
                    bot,
                    event,
                    options
                )

            if not accepted then

                if evaluation == "self_source" then

                    audio.Statistics.IgnoredSelfSounds =
                        audio.Statistics.IgnoredSelfSounds + 1

                elseif evaluation == "out_of_range" then

                    if istable(extra) and extra.Occluded then

                        audio.Statistics.RejectedByOcclusion =
                            audio.Statistics.RejectedByOcclusion + 1

                    else

                        audio.Statistics.RejectedOutOfRange =
                            audio.Statistics.RejectedOutOfRange + 1
                    end

                end

                return false, evaluation, extra
            end

            --------------------------------------------------
            -- SPATIAL / TEMPORAL DEDUPLICATION
            --------------------------------------------------

            local dedupeKey =
                BuildSpatialDedupeKey(event)

            local previousAt =
                tonumber(audio.DedupeEvents[dedupeKey])

            local dedupeWindow = math.max(
                tonumber(CONFIG.AudioPerceptionDeduplicationWindow) or 0.12,
                0
            )

            if previousAt and
                now - previousAt < dedupeWindow then

                audio.Statistics.DuplicateEvents =
                    audio.Statistics.DuplicateEvents + 1

                return false, "deduplicated_sound_burst"
            end

            audio.DedupeEvents[dedupeKey] = now

            --------------------------------------------------
            -- CREATE A GENERIC CLAIM
            --------------------------------------------------

            local claimID =
                BuildClaimID(eventID)

            if not claimID then
                return false, "invalid_claim_id"
            end

            local category =
                isstring(event.Category) and
                event.Category or
                "other"

            local claimCreated, claim =
                Knowledge.CreateClaim(
                    bot,
                    claimID,
                    eventID,
                    "heard_sound_event",
                    category,
                    {

                        Source = "audio_perception",

                        Category = "audio",

                        Description =
                            "This bot detected a spatial sound event.",

                        PriorConfidence = 0.5,

                        PriorWeight = 0.35,

                        ExpiresIn = math.max(
                            tonumber(CONFIG.AudioPerceptionClaimLifetime) or 20,
                            1
                        ),

                        Tags = {
                            "audio",
                            category
                        }
                    }
                )

            if not claimCreated or not istable(claim) then
                return false, "claim_creation_failed"
            end

            audio.Statistics.ClaimsCreated =
                audio.Statistics.ClaimsCreated + 1

            --------------------------------------------------
            -- SUBMIT AUDIO EVIDENCE
            --------------------------------------------------

            local evidenceStrength =
                Clamp(
                    evaluation.Confidence *
                    (0.75 + evaluation.CategoryConfidence * 0.25),
                    0.05,
                    0.98
                )

            local evidenceAccepted, evidenceResult =
                Evidence.Submit(
                    bot,
                    claimID,
                    eventID,
                    "supports",
                    {

                        Source = "audio",

                        Strength = evidenceStrength,

                        Weight = 0.75,

                        Details =
                            "Heard " .. category ..
                            " sound at an estimated distance of " ..
                            math.floor(evaluation.Distance) ..
                            " units, direction " ..
                            tostring(evaluation.RelativeDirection) ..
                            (evaluation.Occluded and " (obstructed)." or "."),

                        Reference =
                            IsValid(event.SourceEntity) and
                            event.SourceEntity or
                            nil,

                        ExpiresIn = math.max(
                            tonumber(CONFIG.AudioPerceptionEvidenceLifetime) or 12,
                            1
                        ),

                        Metadata = {

                            Category = category,

                            SoundName = event.SoundName,

                            OriginalSoundName = event.OriginalSoundName,

                            SoundLevel = event.SoundLevel,

                            Volume = event.Volume,

                            Distance = evaluation.Distance,

                            EstimatedRange = evaluation.EstimatedRange,

                            EffectiveRange = evaluation.EffectiveRange,

                            Direction = CopyVector(evaluation.Direction),

                            RelativeDirection = evaluation.RelativeDirection,

                            Occluded = evaluation.Occluded,

                            SourceEntityIndex = event.SourceIndex
                        }
                    }
                )

            if not evidenceAccepted then

                Knowledge.ForgetClaim(
                    bot,
                    claimID
                )

                audio.Statistics.SubmissionFailures =
                    audio.Statistics.SubmissionFailures + 1

                return false, "evidence_rejected", evidenceResult
            end

            --------------------------------------------------
            -- BUILD THE PER-BOT OBSERVATION
            --------------------------------------------------

            local summary = {

                EventID = eventID,

                ClaimID = claimID,

                Category = category,

                SoundName = event.SoundName,

                OriginalSoundName = event.OriginalSoundName,

                Position = CopyVector(event.Position),

                Direction = CopyVector(evaluation.Direction),

                RelativeDirection = evaluation.RelativeDirection,

                Distance = evaluation.Distance,

                EstimatedRange = evaluation.EstimatedRange,

                EffectiveRange = evaluation.EffectiveRange,

                Confidence = evaluation.Confidence,

                Occluded = evaluation.Occluded,

                SourceEntityIndex = event.SourceIndex,

                SoundLevel = event.SoundLevel,

                Volume = event.Volume,

                CreatedAt = now
            }

            --------------------------------------------------
            -- STORE IN GENERIC MEMORY
            --------------------------------------------------

            local factSubject =
                options.FactSubject or "audio"

            local factKey =
                options.FactKey or "last_heard_event"

            local memoryWritten =
                Memory.SetFact(
                    bot,
                    factSubject,
                    factKey,
                    summary,
                    {

                        Source = "audio",

                        Confidence = evaluation.Confidence,

                        TTL = math.max(
                            tonumber(CONFIG.AudioPerceptionMemoryLifetime) or 15,
                            1
                        )
                    }
                )

            if not memoryWritten then

                audio.Statistics.MemoryWriteFailures =
                    audio.Statistics.MemoryWriteFailures + 1
            end

            --------------------------------------------------
            -- UPDATE PER-BOT AUDIO STATE
            --------------------------------------------------

            audio.RecentEvents[#audio.RecentEvents + 1] =
                summary

            local maximumRecent = 24

            while #audio.RecentEvents > maximumRecent do
                table.remove(audio.RecentEvents, 1)
            end

            local stats =
                audio.Statistics

            stats.EventsHeard =
                stats.EventsHeard + 1

            if evaluation.Occluded then

                stats.OccludedEvents =
                    stats.OccludedEvents + 1
            end

            stats.EvidenceAccepted =
                stats.EvidenceAccepted + 1

            stats.LastEventID = eventID

            stats.LastCategory = category

            stats.LastSoundName = event.SoundName

            stats.LastDistance = evaluation.Distance

            stats.LastEstimatedRange = evaluation.EstimatedRange

            stats.LastDirection = evaluation.RelativeDirection

            stats.LastOccluded = evaluation.Occluded

            stats.LastSeenAt = now

            return true, summary
        end

        --------------------------------------------------
        -- CAPTURE ONE SERVER SOUND EVENT
        --------------------------------------------------

        function API.CaptureSound(data)

            if CONFIG.AudioPerceptionEnabled == false then
                return false, "disabled"
            end

            if not istable(data) then
                return false, "invalid_sound_data"
            end

            local now = CurTime()

            local flags =
                tonumber(data.Flags) or 0

            local ignoredFlags =
                (SND_STOP or 4) +
                (SND_CHANGE_VOL or 1) +
                (SND_CHANGE_PITCH or 2)

            if bit and isfunction(bit.band) and
                bit.band(flags, ignoredFlags) ~= 0 then

                API.GlobalStatistics.EventsIgnoredByFlags =
                    API.GlobalStatistics.EventsIgnoredByFlags + 1

                return false, "sound_control_flag"
            end

            local soundLevel =
                tonumber(data.SoundLevel) or 75

            if soundLevel < tonumber(CONFIG.AudioPerceptionMinSoundLevel) then

                API.GlobalStatistics.EventsIgnoredByLevel =
                    API.GlobalStatistics.EventsIgnoredByLevel + 1

                return false, "sound_level_below_threshold"
            end

            local volume =
                tonumber(data.Volume)

            if volume == nil then
                volume = 1
            end

            volume = Clamp(volume, 0, 1)

            if volume < tonumber(CONFIG.AudioPerceptionMinVolume) then

                API.GlobalStatistics.EventsIgnoredByVolume =
                    API.GlobalStatistics.EventsIgnoredByVolume + 1

                return false, "volume_below_threshold"
            end

            local sourceEntity =
                IsValid(data.Entity) and
                data.Entity or
                nil

            local position = data.Pos

            if not isvector(position) and
                IsValid(sourceEntity) and
                isfunction(sourceEntity.GetPos) then

                local success, entityPosition = pcall(
                    sourceEntity.GetPos,
                    sourceEntity
                )

                if success and isvector(entityPosition) then
                    position = entityPosition
                end
            end

            if not isvector(position) then

                API.GlobalStatistics.EventsIgnoredByPosition =
                    API.GlobalStatistics.EventsIgnoredByPosition + 1

                return false, "missing_spatial_origin"
            end

            local soundTime =
                tonumber(data.SoundTime) or 0

            if soundTime > now + 0.05 then

                API.GlobalStatistics.EventsIgnoredDelayed =
                    API.GlobalStatistics.EventsIgnoredDelayed + 1

                return false, "delayed_sound_not_queued"
            end

            local soundName =
                isstring(data.SoundName) and
                data.SoundName or
                data.OriginalSoundName or
                ""

            local originalSoundName =
                isstring(data.OriginalSoundName) and
                data.OriginalSoundName or
                soundName

            soundName = string.sub(
                string.Trim(soundName),
                1,
                160
            )

            originalSoundName = string.sub(
                string.Trim(originalSoundName),
                1,
                160
            )

            if soundName == "" then
                soundName = originalSoundName
            end

            if soundName == "" then

                API.GlobalStatistics.EventsIgnored =
                    API.GlobalStatistics.EventsIgnored + 1

                return false, "missing_sound_name"
            end

            local category, categoryConfidence =
                ClassifySound(
                    soundName .. " " .. originalSoundName
                )

            API.NextEventID =
                API.NextEventID + 1

            local eventID =
                "audio_event_" .. tostring(API.NextEventID)

            local event = {

                ID = eventID,

                Sequence = API.NextEventID,

                CapturedAt = now,

                SoundName = soundName,

                OriginalSoundName = originalSoundName,

                Category = category,

                CategoryConfidence = categoryConfidence,

                Position = CopyVector(position),

                SourceEntity = sourceEntity,

                SourceIndex =
                    IsValid(sourceEntity) and
                    sourceEntity:EntIndex() or
                    0,

                SoundLevel = Clamp(soundLevel, 0, 511),

                Volume = volume,

                Pitch = tonumber(data.Pitch) or 100,

                Channel = tonumber(data.Channel) or 0,

                Flags = flags
            }

            local maximumEvents = math.floor(
                Clamp(
                    CONFIG.AudioPerceptionMaxEvents,
                    64,
                    4096
                )
            )

            if #API.Events >= maximumEvents then

                table.remove(API.Events, 1)

                API.GlobalStatistics.EventsDropped =
                    API.GlobalStatistics.EventsDropped + 1
            end

            API.Events[#API.Events + 1] =
                event

            API.GlobalStatistics.EventsCaptured =
                API.GlobalStatistics.EventsCaptured + 1

            return true, event
        end

        --------------------------------------------------
        -- PROCESS QUEUED SOUNDS FOR ONE BOT
        --------------------------------------------------

        function API.ProcessPending(
            bot,
            state,
            now
        )
            if not IsValid(bot) or
                CONFIG.AudioPerceptionEnabled == false then

                return 0
            end

            state = state or framework.GetBotState(bot)

            local audio =
                API.EnsureState(
                    bot,
                    state
                )

            if not audio then
                return 0
            end

            now = tonumber(now) or CurTime()

            local alive = true

            if isfunction(bot.Alive) then

                local success, result = pcall(
                    bot.Alive,
                    bot
                )

                if success then
                    alive = result == true
                end
            end

            if not alive then

                audio.LastEventID =
                    API.NextEventID

                return 0
            end

            if #API.Events == 0 then
                return 0
            end

            local oldestEvent =
                API.Events[1]

            if oldestEvent and
                audio.LastEventID < oldestEvent.Sequence - 1 then

                audio.Statistics.QueueOverflows =
                    audio.Statistics.QueueOverflows +
                    (oldestEvent.Sequence - audio.LastEventID - 1)

                audio.LastEventID =
                    oldestEvent.Sequence - 1
            end

            local lifetime = math.max(
                tonumber(CONFIG.AudioPerceptionEventLifetime) or 2.5,
                0.1
            )

            local maximumPerThink = math.floor(
                Clamp(
                    CONFIG.AudioPerceptionMaxEventsPerThink,
                    1,
                    256
                )
            )

            local processed = 0

            for _, event in ipairs(API.Events) do

                if event.Sequence <= audio.LastEventID then
                    continue
                end

                if processed >= maximumPerThink then
                    break
                end

                processed = processed + 1

                audio.LastEventID =
                    event.Sequence

                if now - event.CapturedAt > lifetime then

                    audio.Statistics.ExpiredQueueEvents =
                        audio.Statistics.ExpiredQueueEvents + 1

                    continue
                end

                API.ProcessEvent(
                    bot,
                    state,
                    event,
                    now
                )
            end

            return processed
        end

        --------------------------------------------------
        -- STATUS
        --------------------------------------------------

        function API.GetStatus(bot)

            local audio =
                API.GetState(bot)

            if not audio then
                return nil
            end

            return {

                Version = API.Version,

                Enabled = CONFIG.AudioPerceptionEnabled ~= false,

                QueueLength = #API.Events,

                LastEventID = audio.LastEventID,

                RecentEventCount = #audio.RecentEvents,

                Statistics = table.Copy(audio.Statistics),

                LastEvent =
                    audio.RecentEvents[#audio.RecentEvents]
            }
        end

        function API.PrintStatus(bot, output)

            output = output or Log

            local status =
                API.GetStatus(bot)

            if not status then

                output(
                    "No state for invalid or unmanaged bot."
                )

                return false
            end

            local stats =
                status.Statistics

            output(
                "Bot: " .. bot:Nick()
            )

            output(
                "Queue cursor: " ..
                tostring(status.LastEventID) ..
                " | queue length: " ..
                tostring(status.QueueLength)
            )

            output(
                "Processed: " ..
                tostring(stats.EventsProcessed) ..
                " | heard: " ..
                tostring(stats.EventsHeard) ..
                " | evidence accepted: " ..
                tostring(stats.EvidenceAccepted)
            )

            output(
                "Out of range: " ..
                tostring(stats.RejectedOutOfRange) ..
                " | rejected by obstruction: " ..
                tostring(stats.RejectedByOcclusion) ..
                " | heard through obstruction: " ..
                tostring(stats.OccludedEvents)
            )

            output(
                "Self sounds: " ..
                tostring(stats.IgnoredSelfSounds) ..
                " | duplicates: " ..
                tostring(stats.DuplicateEvents)
            )

            output(
                "Queue overflows: " ..
                tostring(stats.QueueOverflows) ..
                " | expired before processing: " ..
                tostring(stats.ExpiredQueueEvents)
            )

            output(
                "Submission failures: " ..
                tostring(stats.SubmissionFailures) ..
                " | memory write failures: " ..
                tostring(stats.MemoryWriteFailures)
            )

            output(
                "Last: " ..
                tostring(stats.LastCategory) ..
                " | " ..
                tostring(stats.LastSoundName) ..
                " | " ..
                tostring(stats.LastDirection) ..
                " at " ..
                tostring(
                    math.floor(
                        tonumber(stats.LastDistance) or 0
                    )
                ) ..
                " units | estimated range: " ..
                tostring(
                    math.floor(
                        tonumber(stats.LastEstimatedRange) or 0
                    )
                ) ..
                " units | last event occluded: " ..
                tostring(stats.LastOccluded)
            )

            return true
        end

        --------------------------------------------------
        -- SYNTHETIC END-TO-END SELF TEST
        --------------------------------------------------

        function API.RunSelfTest(bot)

            local result = {

                Passed = 0,

                Failed = 0,

                Checks = {}
            }

            local function Check(
                name,
                passed,
                details
            )
                result.Checks[#result.Checks + 1] = {

                    Name = name,

                    Passed = passed == true,

                    Details = tostring(details or "")
                }

                if passed then
                    result.Passed = result.Passed + 1
                else
                    result.Failed = result.Failed + 1
                end
            end

            if not IsValid(bot) then

                Check(
                    "Valid managed bot",
                    false,
                    "Bot is invalid."
                )

                return result
            end

            local state =
                framework.GetBotState(bot)

            local audio =
                API.EnsureState(
                    bot,
                    state
                )

            Check(
                "Per-bot audio state",
                istable(audio),
                "Audio state exists for this managed fakeclient."
            )

            Check(
                "Audio evidence source",
                Evidence.GetSource("audio") ~= nil,
                "The generic audio evidence source is registered."
            )

            if not audio then
                return result
            end

            API.TestSerial =
                API.TestSerial + 1

            local serial =
                API.TestSerial

            local eventID =
                "audio_test_" .. tostring(serial)

            local claimID =
                BuildClaimID(eventID)

            local factSubject =
                "audio_self_test"

            local factKey =
                eventID

            local eyePosition =
                bot:EyePos()

            local forward =
                bot:EyeAngles():Forward()

            local testPosition =
                eyePosition + forward * 96

            local now =
                CurTime()

            local testSoundName =
                "weapons/test/test_fire_" ..
                tostring(serial) ..
                ".wav"

            local event = {

                ID = eventID,

                CapturedAt = now,

                SoundName = testSoundName,

                OriginalSoundName = testSoundName,

                Category = "weapon",

                CategoryConfidence = 0.9,

                Position = CopyVector(testPosition),

                SourceEntity = nil,

                SourceIndex = 0,

                SoundLevel =
                    Clamp(
                        CONFIG.AudioPerceptionReferenceSoundLevel,
                        1,
                        180
                    ),

                Volume = 1
            }

            -- Self-tests must not pollute live status counters,
            -- recent observations, or the real event dedupe cache.

            local previousStatistics =
                table.Copy(audio.Statistics)

            local memoryState =
                Memory.GetState(bot)

            local knowledgeState =
                Knowledge.GetState(bot)

            local evidenceState =
                Evidence.GetState(bot)

            local previousMemoryStatistics =
                memoryState and
                table.Copy(memoryState.Statistics) or
                nil

            local previousMemoryLastUpdated =
                memoryState and
                memoryState.LastUpdated or
                nil

            local previousKnowledgeStatistics =
                knowledgeState and
                table.Copy(knowledgeState.Statistics) or
                nil

            local previousKnowledgeLastUpdated =
                knowledgeState and
                knowledgeState.LastUpdated or
                nil

            local previousEvidenceStatistics =
                evidenceState and
                table.Copy(evidenceState.Stats) or
                nil

            local previousEvidenceLastEventAt =
                evidenceState and
                evidenceState.LastEventAt or
                nil

            local previousEvidenceLastSource =
                evidenceState and
                evidenceState.LastSource or
                nil

            local previousEvidenceLastClaim =
                evidenceState and
                evidenceState.LastClaim or
                nil

            -- Snapshot the complete mutable per-bot audio state touched
            -- by ProcessEvent. A count-only snapshot is insufficient:
            -- when RecentEvents is at its cap, inserting the test event
            -- evicts a real observation that removing the test event cannot
            -- bring back. ProcessEvent may also prune old dedupe entries.
            local previousRecentEvents =
                table.Copy(audio.RecentEvents)

            local previousSeenEventIDs =
                table.Copy(audio.SeenEventIDs)

            local previousDedupeEvents =
                table.Copy(audio.DedupeEvents)

            local previousLastDedupePrune =
                audio.LastDedupePrune

            local testDedupeKey =
                BuildSpatialDedupeKey(event)

            local previousSeenTimestamp =
                audio.SeenEventIDs[eventID]

            local previousDedupeTimestamp =
                audio.DedupeEvents[testDedupeKey]

            local estimatedRange =
                API.EstimateAudibleRange(
                    event.SoundLevel,
                    event.Volume
                )

            Check(
                "Audible range estimate",
                isnumber(estimatedRange) and estimatedRange > 0,
                "Estimated range: " .. tostring(math.floor(estimatedRange))
            )

            local evaluated, evaluation =
                API.EvaluateEvent(
                    bot,
                    event,
                    {
                        SkipOcclusion = true
                    }
                )

            Check(
                "Sound within estimated range",
                evaluated == true and istable(evaluation),
                evaluated and
                    "Synthetic sound event is audible." or
                    tostring(evaluation)
            )

            local processed, summary =
                API.ProcessEvent(
                    bot,
                    state,
                    event,
                    now,
                    {

                        SkipOcclusion = true,

                        FactSubject = factSubject,

                        FactKey = factKey
                    }
                )

            Check(
                "Synthetic sound processed",
                processed == true and istable(summary),
                processed and
                    "Per-bot event evaluation completed." or
                    tostring(summary)
            )

            local claim =
                Knowledge.GetClaim(
                    bot,
                    claimID
                )

            Check(
                "Knowledge claim created",
                istable(claim) and
                claim.Predicate == "heard_sound_event" and
                claim.Value == "weapon",
                istable(claim) and
                    tostring(claim.Predicate) .. "=" .. tostring(claim.Value) or
                    "Claim is missing."
            )

            local hasEvidence =
                istable(claim) and
                (tonumber(claim.EvidenceCount) or 0) > 0

            Check(
                "Audio evidence accepted",
                hasEvidence,
                hasEvidence and
                    "Claim has audio evidence." or
                    "Claim has no attached evidence."
            )

            local fact =
                Memory.GetFact(
                    bot,
                    factSubject,
                    factKey
                )

            Check(
                "Observation stored in memory",
                istable(fact) and
                fact.EventID == eventID,
                istable(fact) and
                    "Per-bot audio fact is present." or
                    "Audio fact is missing."
            )

            local duplicate, duplicateReason =
                API.ProcessEvent(
                    bot,
                    state,
                    event,
                    now + 0.01,
                    {

                        SkipOcclusion = true,

                        FactSubject = factSubject,

                        FactKey = factKey
                    }
                )

            Check(
                "Duplicate event rejected",
                duplicate == false and
                duplicateReason == "duplicate_event",
                tostring(duplicateReason)
            )

            local ownSound, ownReason =
                API.EvaluateEvent(
                    bot,
                    {

                        ID = "audio_self_source_test",

                        Position = CopyVector(testPosition),

                        SourceEntity = bot,

                        SoundLevel = event.SoundLevel,

                        Volume = event.Volume
                    },
                    {
                        SkipOcclusion = true
                    }
                )

            Check(
                "Own sound ignored",
                ownSound == false and
                ownReason == "self_source",
                tostring(ownReason)
            )

            local farPosition =
                eyePosition + forward *
                (estimatedRange * 2 + 256)

            local farSound, farReason =
                API.EvaluateEvent(
                    bot,
                    {

                        ID = "audio_out_of_range_test",

                        Position = CopyVector(farPosition),

                        SoundLevel = event.SoundLevel,

                        Volume = event.Volume
                    },
                    {
                        SkipOcclusion = true
                    }
                )

            Check(
                "Sound outside estimated range rejected",
                farSound == false and
                farReason == "out_of_range",
                tostring(farReason)
            )

            --------------------------------------------------
            -- TEST CLEANUP
            --------------------------------------------------

            local evidenceRemoved =
                Evidence.Withdraw(
                    bot,
                    claimID,
                    eventID,
                    "audio"
                )

            local claimRemoved =
                Knowledge.ForgetClaim(
                    bot,
                    claimID
                )

            local factRemoved =
                Memory.ForgetFact(
                    bot,
                    factSubject,
                    factKey
                )

            Check(
                "Synthetic test data cleaned",
                evidenceRemoved == true and
                claimRemoved == true and
                factRemoved == true,
                "Evidence: " .. tostring(evidenceRemoved) ..
                ", claim: " .. tostring(claimRemoved) ..
                ", fact: " .. tostring(factRemoved)
            )

            --------------------------------------------------
            -- RESTORE DIAGNOSTIC / DEDUPE STATE
            --------------------------------------------------

            -- Restore complete collections, not just the synthetic
            -- keys. ProcessEvent can prune old entries and its bounded
            -- RecentEvents list can evict a real event when already full.
            audio.SeenEventIDs =
                previousSeenEventIDs

            audio.DedupeEvents =
                previousDedupeEvents

            audio.RecentEvents =
                previousRecentEvents

            audio.LastDedupePrune =
                previousLastDedupePrune

            audio.Statistics =
                previousStatistics

            if memoryState and previousMemoryStatistics then

                memoryState.Statistics =
                    previousMemoryStatistics

                memoryState.LastUpdated =
                    previousMemoryLastUpdated
            end

            if knowledgeState and previousKnowledgeStatistics then

                knowledgeState.Statistics =
                    previousKnowledgeStatistics

                knowledgeState.LastUpdated =
                    previousKnowledgeLastUpdated
            end

            if evidenceState and previousEvidenceStatistics then

                evidenceState.Stats =
                    previousEvidenceStatistics

                evidenceState.LastEventAt =
                    previousEvidenceLastEventAt

                evidenceState.LastSource =
                    previousEvidenceLastSource

                evidenceState.LastClaim =
                    previousEvidenceLastClaim
            end

            local diagnosticsClean =
                audio.RecentEvents == previousRecentEvents and
                audio.SeenEventIDs == previousSeenEventIDs and
                audio.DedupeEvents == previousDedupeEvents and
                audio.LastDedupePrune == previousLastDedupePrune and
                audio.Statistics.EventsProcessed == previousStatistics.EventsProcessed and
                audio.Statistics.EventsHeard == previousStatistics.EventsHeard and
                audio.Statistics.EvidenceAccepted == previousStatistics.EvidenceAccepted

            Check(
                "Synthetic test does not pollute live diagnostics",
                diagnosticsClean,
                diagnosticsClean and
                    "Counters, recent events, and deduplication state restored." or
                    "One or more live diagnostic fields changed."
            )

            return result
        end

        --------------------------------------------------
        -- LIFECYCLE
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            API.EnsureState(
                bot,
                state
            )
        end

        self.OnBotSpawn = function(module, bot, state)

            API.ResetState(
                bot,
                state
            )
        end

        self.OnBotDeath = function(module, bot, state)

            API.ResetState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(
            module,
            bot,
            state
        )
            if CONFIG.AudioPerceptionEnabled == false then
                return
            end

            API.ProcessPending(
                bot,
                state,
                CurTime()
            )
        end

        --------------------------------------------------
        -- GLOBAL SOUND EVENT HOOK
        --------------------------------------------------

        hook.Add(
            "EntityEmitSound",
            "ZCAI_AudioPerception",
            function(data)

                if CONFIG.AudioPerceptionEnabled == false then
                    return
                end

                API.CaptureSound(data)

                -- Do not return true or false. ZCAI observes
                -- sound events and never modifies or suppresses
                -- the sound being played.
            end
        )

        --------------------------------------------------
        -- COMMAND: AUDIO PERCEPTION STATUS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_audio_perception",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== AUDIO PERCEPTION ==========")

                Log(
                    "Enabled: " ..
                    tostring(CONFIG.AudioPerceptionEnabled ~= false)
                )

                Log(
                    "Hook installed: true | queued events: " ..
                    tostring(#API.Events)
                )

                Log(
                    "Events captured: " ..
                    tostring(API.GlobalStatistics.EventsCaptured) ..
                    " | dropped: " ..
                    tostring(API.GlobalStatistics.EventsDropped)
                )

                Log(
                    "Ignored flags: " ..
                    tostring(API.GlobalStatistics.EventsIgnoredByFlags) ..
                    " | low sound level: " ..
                    tostring(API.GlobalStatistics.EventsIgnoredByLevel) ..
                    " | low volume: " ..
                    tostring(API.GlobalStatistics.EventsIgnoredByVolume)
                )

                local botCount = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botCount = botCount + 1

                    API.PrintStatus(
                        bot,
                        Log
                    )
                end

                Log(
                    "Managed bots: " ..
                    tostring(botCount)
                )

                Log("======================================")
            end
        )

        --------------------------------------------------
        -- COMMAND: AUDIO PERCEPTION SELF TEST
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_audio_perception_test",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== AUDIO PERCEPTION TEST ==========")

                local totalPassed = 0

                local totalFailed = 0

                local botsTested = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botsTested = botsTested + 1

                    Log(
                        "Testing bot: " ..
                        bot:Nick()
                    )

                    local test =
                        API.RunSelfTest(bot)

                    for _, check in ipairs(test.Checks) do

                        Log(
                            (check.Passed and "[PASS] " or "[FAIL] ") ..
                            check.Name ..
                            " - " ..
                            check.Details
                        )
                    end

                    totalPassed =
                        totalPassed + test.Passed

                    totalFailed =
                        totalFailed + test.Failed

                    Log(
                        "Bot result: " ..
                        test.Passed ..
                        "/" ..
                        (test.Passed + test.Failed) ..
                        " passed."
                    )
                end

                Log("-------------------------------------------")

                Log(
                    "Bots tested: " ..
                    tostring(botsTested)
                )

                Log(
                    "Total checks passed: " ..
                    tostring(totalPassed)
                )

                Log(
                    "Total checks failed: " ..
                    tostring(totalFailed)
                )

                Log("===========================================")
            end
        )

        --------------------------------------------------
        -- PUBLISH API
        --------------------------------------------------

        framework.AudioPerception = API

        Log(
            "Initialized. EntityEmitSound capture enabled; " ..
            "per-bot evaluation, direction estimation, memory, " ..
            "knowledge, and evidence integration ready."
        )
    end
})
