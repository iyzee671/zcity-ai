--[[
    ZCAI - Sandbox Social Perception
    Version: 0.1.0

    Observes the actual outputs of Z-City's randomized gesture and phrase
    wheels. It does not infer which wheel item the player selected.

    Gesture observations are accepted per bot only when that bot has a recent
    visible-player observation. Phrase observations are accepted per bot only
    when the audio-perception module confirms that bot heard the matching
    sound from the matching emitter.

    Recognized meanings describe the surface form of an expression. They do
    not change disposition, trust, reputation, or team membership, and do
    not independently trigger a reply.

    Nearby outputs from one player are merged into one familiarity episode.
    This prevents a gesture and its associated phrase from counting as two
    separate encounters.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("sandbox_social_perception", {

    Priority = 63,

    Dependencies = {
        "bot_management",
        "perception",
        "audio_perception",
        "sandbox_social_signals",
        "sandbox_familiarity"
    },

    Initialize = function(self, framework)

        local Familiarity = framework.SandboxFamiliarity
        local Audio = framework.AudioPerception

        if not istable(Familiarity) or
            not isfunction(Familiarity.EnsureState) or
            not isfunction(Familiarity.RecordInteraction) then

            framework.Log("[SANDBOX SOCIAL PERCEPTION] Familiarity API unavailable.")
            return false
        end

        if not istable(Audio) or
            not isfunction(Audio.GetState) then

            framework.Log("[SANDBOX SOCIAL PERCEPTION] Per-bot audio perception API unavailable.")
            return false
        end

        local API = {}

        API.Version = "0.1.1"

        API.Settings = {
            MaximumGestureDistance = 1000,
            MaximumPerceptionAge = 1.5,
            MaximumEventAge = 3,
            MergeWindow = 1.5,
            DuplicateWindow = 0.30,
            MaximumQueuedEvents = 256,
            MaximumEventsPerThink = 8,
            MaximumSignalsPerEpisode = 8,
            MaximumRecentEpisodes = 8,
            EpisodeRetention = 12,
            ProcessedEventRetention = 10
        }

        API.Statistics = {
            RawGestureEvents = 0,
            RawPhraseEvents = 0,
            EventsQueued = 0,
            EventsDropped = 0,
            DuplicateRawEvents = 0,
            EventsObserved = 0,
            EpisodesCreated = 0,
            EventsMerged = 0,
            GestureEventsNotVisible = 0,
            PhraseEventsNotHeard = 0,
            InvalidActors = 0,
            FamiliarityWriteFailures = 0
        }

        API.Events = {}
        API.NextEventID = 0
        API.LastCandidatePrune = 0
        API.LastRawEventAt = {}

        framework.SandboxSocialPerception = API

        local function Log(message)
            framework.Log("[SANDBOX SOCIAL PERCEPTION] " .. tostring(message))
        end

        local function NormalizeToken(value)
            if not isstring(value) then return nil end

            local normalized = string.lower(string.Trim(value))
            normalized = string.gsub(normalized, "%s+", "_")

            if normalized == "" then return nil end
            return normalized
        end

        local function NormalizeSoundName(value)
            if not isstring(value) then return nil end

            local normalized = string.lower(string.Trim(value))
            normalized = string.gsub(normalized, "\\", "/")
            normalized = string.gsub(normalized, "^%*+", "")
            normalized = string.gsub(normalized, "^sound/", "")
            normalized = string.gsub(normalized, "^%./+", "")
            normalized = string.gsub(normalized, "^%s+", "")
            normalized = string.gsub(normalized, "%s+$", "")

            if normalized == "" then return nil end
            return normalized
        end

        local function CopySignal(signal)
            return {
                Channel = signal.Channel,
                Type = signal.Type,
                Token = signal.Token,
                Category = signal.Category,
                Meaning = signal.Meaning,
                At = signal.At
            }
        end

        --------------------------------------------------
        -- GESTURE CATALOG
        --------------------------------------------------

        -- These are the ten outputs currently exposed by Z-City's randomized
        -- gesture wheel: seven act activities and three Z-Manip animations.
        API.GestureWheel = {
            "wave",
            "salute",
            "halt",
            "group",
            "forward",
            "disagree",
            "becon",
            "point",
            "fuckyou",
            "thumb_up"
        }

        local GESTURE_DEFINITIONS = {
            {
                Name = "wave",
                Constants = {"ACT_GMOD_GESTURE_WAVE"},
                Meaning = "greeting",
                Category = "social_greeting"
            },
            {
                Name = "salute",
                Constants = {"ACT_GMOD_TAUNT_SALUTE"},
                Meaning = "respect_gesture",
                Category = "social_gesture"
            },
            {
                Name = "halt",
                Constants = {"ACT_SIGNAL_HALT"},
                Meaning = "halt_signal",
                Category = "directional_signal"
            },
            {
                Name = "group",
                Constants = {"ACT_SIGNAL_GROUP"},
                Meaning = "group_signal",
                Category = "directional_signal"
            },
            {
                Name = "forward",
                Constants = {"ACT_SIGNAL_FORWARD", "ACT_SIGNAL_ADVANCE"},
                Meaning = "advance_signal",
                Category = "directional_signal"
            },
            {
                Name = "disagree",
                Constants = {"ACT_GMOD_GESTURE_DISAGREE"},
                Meaning = "disagreement_gesture",
                Category = "social_gesture"
            },
            {
                Name = "becon",
                Constants = {"ACT_GMOD_GESTURE_BECON"},
                Meaning = "beckoning_gesture",
                Category = "social_gesture"
            },
            {
                Name = "bow",
                Constants = {"ACT_GMOD_GESTURE_BOW"},
                Meaning = "respect_gesture",
                Category = "social_gesture"
            },
            {
                Name = "agree",
                Constants = {"ACT_GMOD_GESTURE_AGREE"},
                Meaning = "agreement_gesture",
                Category = "social_gesture"
            },
            {
                Name = "cheer",
                Constants = {"ACT_GMOD_TAUNT_CHEER"},
                Meaning = "celebration_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "laugh",
                Constants = {"ACT_GMOD_TAUNT_LAUGH"},
                Meaning = "amusement_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "muscle",
                Constants = {"ACT_GMOD_TAUNT_MUSCLE"},
                Meaning = "showing_off_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "pers",
                Constants = {"ACT_GMOD_TAUNT_PERSISTENCE"},
                Meaning = "pose_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "dance",
                Constants = {"ACT_GMOD_TAUNT_DANCE"},
                Meaning = "dance_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "robot",
                Constants = {"ACT_GMOD_TAUNT_ROBOT"},
                Meaning = "robotic_gesture",
                Category = "performative_gesture"
            },
            {
                Name = "zombie",
                Constants = {"ACT_GMOD_TAUNT_ZOMBIE"},
                Meaning = "zombie_gesture",
                Category = "performative_gesture"
            }
        }

        API.GestureActivities = {}
        API.GestureActivityMap = {}

        for _, definition in ipairs(GESTURE_DEFINITIONS) do
            for _, constantName in ipairs(definition.Constants) do
                local activity = _G[constantName]

                if isnumber(activity) then
                    API.GestureActivities[definition.Name] = activity
                    API.GestureActivityMap[activity] = {
                        Name = definition.Name,
                        Category = definition.Category,
                        Meaning = definition.Meaning
                    }
                end
            end
        end

        local ZMANIP_GESTURES = {
            point = {
                Name = "point",
                Category = "social_gesture",
                Meaning = "pointing_gesture"
            },
            fuckyou = {
                Name = "fuckyou",
                Category = "social_gesture",
                Meaning = "insulting_gesture"
            },
            thump_up = {
                Name = "thumb_up",
                Category = "social_acknowledgement",
                Meaning = "positive_acknowledgement"
            },
            thumb_up = {
                Name = "thumb_up",
                Category = "social_acknowledgement",
                Meaning = "positive_acknowledgement"
            }
        }

        function API.ClassifyTauntActivity(activity)
            if not isnumber(activity) then return nil end

            local definition = API.GestureActivityMap[activity]
            if not istable(definition) then return nil end

            return {
                Type = "gesture",
                Name = definition.Name,
                Category = definition.Category,
                Meaning = definition.Meaning,
                Recognized = true
            }
        end

        function API.ClassifyZManipAnimation(animation)
            local normalized = NormalizeToken(animation)
            if not normalized then return nil end

            local definition = ZMANIP_GESTURES[normalized]
            if not istable(definition) then return nil end

            return {
                Type = "gesture",
                Name = definition.Name,
                Category = definition.Category,
                Meaning = definition.Meaning,
                Recognized = true
            }
        end

        --------------------------------------------------
        -- PHRASE CATALOG
        --------------------------------------------------

        API.PhraseCatalog = {}
        API.PhraseCatalogCounts = {
            Default = 0,
            Context = 0
        }

        local DEFAULT_PHRASE_MEANINGS = {
            hi = "greeting",
            question = "question",
            answer = "answer",
            vanswer = "answer",
            sorry = "apology",
            squad_affirm = "affirmation",
            holddownspot = "instruction",
            imstickinghere = "status_update",
            cit_hit = "pain_response",
            cit_remarks = "ambient_comment",
            cit_bench = "ambient_comment",
            cit_pedestrian = "ambient_comment",
            cit_alert = "alarm_expression"
        }

        local CONTEXT_PHRASE_MEANINGS = {
            scared = "fear_expression",
            yell = "alarm_or_pain_expression",
            cheer = "celebration_expression",
            satisfied = "positive_reaction",
            ["yell for help"] = "help_call",
            ["someone died"] = "death_reaction",
            ["die!"] = "aggressive_shout"
        }

        local function AddPhraseCatalogEntry(path, entry)
            local normalized = NormalizeSoundName(path)
            if not normalized or not istable(entry) then return false end

            API.PhraseCatalog[normalized] = entry
            return true
        end

        function API.RebuildPhraseCatalog()
            API.PhraseCatalog = {}
            API.PhraseCatalogCounts = {
                Default = 0,
                Context = 0
            }

            -- The default wheel selects a random entry and random numbered
            -- variant from the global Z-City phrase table.
            if istable(phrases) then
                for _, voiceSet in pairs(phrases) do
                    if not istable(voiceSet) then continue end

                    for _, phrase in ipairs(voiceSet) do
                        if not istable(phrase) or
                            not isstring(phrase[1]) or
                            not isstring(phrase[2]) then
                            continue
                        end

                        local first = tonumber(phrase[3])
                        local last = tonumber(phrase[4])

                        if not first or not last or last < first then
                            continue
                        end

                        local baseName = string.match(phrase[1], "([^/]+)$") or phrase[1]
                        baseName = string.lower(baseName)

                        local meaning = DEFAULT_PHRASE_MEANINGS[baseName] or
                            "unclassified_phrase"

                        for number = first, last do
                            local padded = number < 10 and ("0" .. number) or tostring(number)
                            local path = phrase[1] .. padded .. phrase[2]

                            if AddPhraseCatalogEntry(path, {
                                Type = "phrase",
                                Category = "default_phrase",
                                PhraseType = baseName,
                                Meaning = meaning,
                                Recognized = true
                            }) then
                                API.PhraseCatalogCounts.Default =
                                    API.PhraseCatalogCounts.Default + 1
                            end
                        end
                    end
                end
            end

            -- The context wheel exposes these named sets, then randomly
            -- selects one sound file from the selected set.
            if istable(contextPhrases) then
                for _, voiceSet in pairs(contextPhrases) do
                    if not istable(voiceSet) then continue end

                    for contextName, soundList in pairs(voiceSet) do
                        if not istable(soundList) then continue end

                        local contextKey = string.lower(tostring(contextName))
                        local meaning = CONTEXT_PHRASE_MEANINGS[contextKey] or
                            "unclassified_context_expression"

                        for _, path in ipairs(soundList) do
                            if AddPhraseCatalogEntry(path, {
                                Type = "phrase",
                                Category = "context_phrase",
                                PhraseType = contextKey,
                                Meaning = meaning,
                                Recognized = true
                            }) then
                                API.PhraseCatalogCounts.Context =
                                    API.PhraseCatalogCounts.Context + 1
                            end
                        end
                    end
                end
            end

            return API.PhraseCatalogCounts
        end

        API.RebuildPhraseCatalog()

        local function IsKnownVoicePrefix(path)
            return string.match(path, "^vo/") ~= nil or
                string.match(path, "^mercenary/") ~= nil or
                string.match(path, "^national_guard/") ~= nil or
                string.match(path, "^n51/") ~= nil or
                string.match(path, "^specops/") ~= nil or
                string.match(path, "^zbattle/") ~= nil
        end

        function API.ClassifyPhraseSound(soundName, speaker)
            local normalized = NormalizeSoundName(soundName)
            if not normalized then return nil end

            local catalogEntry = API.PhraseCatalog[normalized]
            if istable(catalogEntry) then
                local copy = table.Copy(catalogEntry)
                copy.SoundName = normalized
                return copy
            end

            -- Pain variants are chosen from local server-side tables in
            -- sv_phrases.lua, so they cannot be enumerated from phrases.
            local isPainAsset =
                string.match(normalized, "^vo/npc/male01/moan%d+%.wav$") or
                string.match(normalized, "^vo/npc/female01/moan%d+%.wav$") or
                string.match(normalized, "^vo/npc/male01/pain%d+%.wav$") or
                string.match(normalized, "^vo/npc/female01/pain%d+%.wav$") or
                string.match(normalized, "^vo/npc/female01/ow%d+%.wav$")

            if isPainAsset then
                return {
                    Type = "phrase",
                    Category = "pain_vocalization",
                    PhraseType = "pain",
                    Meaning = "pain_vocalization",
                    SoundName = normalized,
                    Recognized = true
                }
            end

            -- Some Z-City player classes replace the default random phrase
            -- bank with their own normal voice assets.
            if IsValid(speaker) and
                istable(hg) and
                isfunction(hg.GetPlayerClassPhrases) then

                local success, classPhrases = pcall(
                    hg.GetPlayerClassPhrases,
                    speaker,
                    "normal"
                )

                if success and istable(classPhrases) then
                    for _, path in ipairs(classPhrases) do
                        if NormalizeSoundName(path) == normalized then
                            return {
                                Type = "phrase",
                                Category = "class_phrase",
                                PhraseType = "class_normal",
                                Meaning = "unclassified_class_phrase",
                                SoundName = normalized,
                                Recognized = true
                            }
                        end
                    end
                end
            end

            -- Bloodz/Groove class phrases use a dynamically selected asset.
            if istable(hg) and istable(hg.ghetto_phrases) then
                for _, path in ipairs(hg.ghetto_phrases) do
                    if NormalizeSoundName(path) == normalized then
                        return {
                            Type = "phrase",
                            Category = "class_phrase",
                            PhraseType = "class_normal",
                            Meaning = "unclassified_class_phrase",
                            SoundName = normalized,
                            Recognized = true
                        }
                    end
                end
            end

            -- Retain other known Z-City voice files as unclassified. The
            -- path is evidence that a voice asset played, not evidence of
            -- what the speaker intended to communicate.
            if IsKnownVoicePrefix(normalized) then
                return {
                    Type = "phrase",
                    Category = "voice_asset",
                    PhraseType = "unclassified",
                    Meaning = "unclassified_voice_phrase",
                    SoundName = normalized,
                    Recognized = true
                }
            end

            return nil
        end

        --------------------------------------------------
        -- PER-BOT OBSERVATION STATE
        --------------------------------------------------

        function API.CreateState()
            return {
                Schema = 1,
                Episodes = {},
                ProcessedEvents = {},
                EventCursor = 1,
                LastObserved = nil,
                Statistics = {
                    EventsObserved = 0,
                    EpisodesCreated = 0,
                    EventsMerged = 0,
                    GestureEventsNotVisible = 0,
                    PhraseEventsNotHeard = 0,
                    FamiliarityWriteFailures = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.sandboxSocialPerception) or
                state.sandboxSocialPerception.Schema ~= 1 then
                state.sandboxSocialPerception = API.CreateState()
            end

            local social = state.sandboxSocialPerception
            social.Episodes = istable(social.Episodes) and social.Episodes or {}
            social.ProcessedEvents = istable(social.ProcessedEvents) and
                social.ProcessedEvents or {}
            social.EventCursor = math.max(1, math.floor(
                tonumber(social.EventCursor) or 1
            ))
            social.Statistics = istable(social.Statistics) and
                social.Statistics or {}

            for key, value in pairs(API.CreateState().Statistics) do
                social.Statistics[key] = tonumber(social.Statistics[key]) or value
            end

            return social
        end

        --------------------------------------------------
        -- EVENT CAPTURE
        --------------------------------------------------

        local function IsManagedBot(entity)
            return IsValid(entity) and
                istable(framework.Bots) and
                framework.Bots[entity] ~= nil
        end

        local function ResolveSpeaker(emitter)
            if not IsValid(emitter) then return nil end

            if emitter:IsPlayer() then
                return emitter
            end

            if istable(hg) and isfunction(hg.RagdollOwner) then
                local success, owner = pcall(hg.RagdollOwner, emitter)
                if success and IsValid(owner) and owner:IsPlayer() then
                    return owner
                end
            end

            return nil
        end

        local function QueueEvent(speaker, channel, signal, emitterIndex, now)
            if framework.ActiveModeID ~= "sandbox" then return false end

            if not IsValid(speaker) or
                not speaker:IsPlayer() or
                not speaker:Alive() or
                IsManagedBot(speaker) then
                API.Statistics.InvalidActors =
                    API.Statistics.InvalidActors + 1
                return false
            end

            if not istable(signal) or signal.Recognized ~= true then
                return false
            end

            now = tonumber(now) or CurTime()

            local token = signal.Name or signal.SoundName
            if not isstring(token) or token == "" then return false end

            local dedupeKey = tostring(speaker:EntIndex()) .. "|" ..
                tostring(channel) .. "|" .. string.lower(token)

            local previousAt = API.LastRawEventAt[dedupeKey]
            if isnumber(previousAt) and
                now - previousAt <= API.Settings.DuplicateWindow then
                API.Statistics.DuplicateRawEvents =
                    API.Statistics.DuplicateRawEvents + 1
                return false
            end

            API.LastRawEventAt[dedupeKey] = now

            if #API.Events >= API.Settings.MaximumQueuedEvents then
                table.remove(API.Events, 1)
                API.Statistics.EventsDropped =
                    API.Statistics.EventsDropped + 1
            end

            API.NextEventID = API.NextEventID + 1

            API.Events[#API.Events + 1] = {
                ID = API.NextEventID,
                Speaker = speaker,
                SpeakerIndex = speaker:EntIndex(),
                EmitterIndex = tonumber(emitterIndex) or speaker:EntIndex(),
                Channel = channel,
                Type = signal.Type,
                Token = token,
                Category = signal.Category,
                Meaning = signal.Meaning,
                SoundName = signal.SoundName,
                At = now
            }

            API.Statistics.EventsQueued =
                API.Statistics.EventsQueued + 1

            if channel == "gesture" then
                API.Statistics.RawGestureEvents =
                    API.Statistics.RawGestureEvents + 1
            else
                API.Statistics.RawPhraseEvents =
                    API.Statistics.RawPhraseEvents + 1
            end

            return true
        end

        local function OnPlayerStartTaunt(speaker, activity)
            if not IsValid(speaker) or not speaker:IsPlayer() then return end

            local signal = API.ClassifyTauntActivity(activity)
            if not signal then return end

            QueueEvent(
                speaker,
                "gesture",
                signal,
                speaker:EntIndex(),
                CurTime()
            )
        end

        local function OnZManipGesture(speaker, animation)
            if not IsValid(speaker) or not speaker:IsPlayer() then return end

            local signal = API.ClassifyZManipAnimation(animation)
            if not signal then return end

            QueueEvent(
                speaker,
                "gesture",
                signal,
                speaker:EntIndex(),
                CurTime()
            )
        end

        local function OnEntityEmitSound(data)
            if not istable(data) then return end
            if not isstring(data.SoundName) then return end

            local speaker = ResolveSpeaker(data.Entity)
            if not IsValid(speaker) or not speaker:IsPlayer() then return end

            local signal = API.ClassifyPhraseSound(data.SoundName, speaker)
            if not signal then return end

            QueueEvent(
                speaker,
                "phrase",
                signal,
                IsValid(data.Entity) and data.Entity:EntIndex() or speaker:EntIndex(),
                CurTime()
            )
        end

        hook.Add(
            "PlayerStartTaunt",
            "ZCAI.SandboxSocialPerception.PlayerStartTaunt",
            OnPlayerStartTaunt
        )

        hook.Add(
            "ZCAI_ZManipGesture",
            "ZCAI.SandboxSocialPerception.ZManipGesture",
            OnZManipGesture
        )

        hook.Add(
            "EntityEmitSound",
            "ZCAI.SandboxSocialPerception.EntityEmitSound",
            OnEntityEmitSound
        )

        --------------------------------------------------
        -- OBSERVER-SPECIFIC VALIDATION
        --------------------------------------------------

        local function GetVisibleObservation(bot, speaker, state, now)
            if not IsValid(bot) or
                not IsValid(speaker) or
                not istable(state) then
                return nil
            end

            local perception = state.perception
            if not istable(perception) or
                not istable(perception.NearbyPlayers) then
                return nil
            end

            local lastScan = tonumber(perception.LastScan) or 0
            if now - lastScan > API.Settings.MaximumPerceptionAge then
                return nil
            end

            if bot:GetPos():Distance(speaker:GetPos()) >
                API.Settings.MaximumGestureDistance then
                return nil
            end

            for _, record in ipairs(perception.NearbyPlayers) do
                if istable(record) and
                    record.Entity == speaker and
                    record.Visible == true and
                    IsValid(record.Entity) then
                    return record
                end
            end

            return nil
        end

        local function HasHeardPhrase(bot, state, event, now)
            local audio = Audio.GetState(bot)
            if not istable(audio) or not istable(audio.RecentEvents) then
                return false
            end

            local wantedSound = NormalizeSoundName(event.SoundName)
            if not wantedSound then return false end

            for i = #audio.RecentEvents, 1, -1 do
                local heard = audio.RecentEvents[i]

                if not istable(heard) then continue end

                local createdAt = tonumber(heard.CreatedAt) or 0
                if now - createdAt > API.Settings.MaximumEventAge then
                    break
                end

                -- Match this sound instance, not an older replay of the same
                -- asset from the same player.
                if math.abs(createdAt - event.At) > 0.75 then
                    continue
                end

                local sameEmitter =
                    tonumber(heard.SourceEntityIndex) == event.EmitterIndex or
                    tonumber(heard.SourceEntityIndex) == event.SpeakerIndex

                if not sameEmitter then continue end

                local heardSound = NormalizeSoundName(heard.SoundName)
                local originalSound = NormalizeSoundName(heard.OriginalSoundName)

                if heardSound == wantedSound or originalSound == wantedSound then
                    return true, heard
                end
            end

            return false
        end

        local function CanObserveEvent(bot, state, event, now)
            if event.Channel == "gesture" then
                local observation = GetVisibleObservation(
                    bot,
                    event.Speaker,
                    state,
                    now
                )

                return observation ~= nil, observation and "visible" or "not_visible"
            end

            if event.Channel == "phrase" then
                local heard, summary = HasHeardPhrase(
                    bot,
                    state,
                    event,
                    now
                )

                return heard, heard and summary or "not_heard"
            end

            return false, "unknown_channel"
        end

        --------------------------------------------------
        -- FAMILIARITY EPISODES
        --------------------------------------------------

        function API.ShouldMergeEpisode(lastAt, now)
            lastAt = tonumber(lastAt)
            now = tonumber(now)

            if not lastAt or not now or now < lastAt then
                return false
            end

            return now - lastAt <= API.Settings.MergeWindow
        end

        function API.IsDuplicateSignal(lastAt, now)
            lastAt = tonumber(lastAt)
            now = tonumber(now)

            if not lastAt or not now or now < lastAt then
                return false
            end

            return now - lastAt <= API.Settings.DuplicateWindow
        end

        local function FindRecentInboundEntry(bot, state, speaker, now)
            local familiarity = Familiarity.EnsureState(bot, state)
            if not istable(familiarity) or not istable(familiarity.Contacts) then
                return nil
            end

            local index = speaker:EntIndex()
            local contact = familiarity.Contacts[index]

            if not istable(contact) or
                contact.Entity ~= speaker or
                not istable(contact.History) then
                return nil
            end

            for i = #contact.History, 1, -1 do
                local entry = contact.History[i]

                if not istable(entry) then continue end

                local age = now - (tonumber(entry.At) or 0)

                if age > API.Settings.MergeWindow then
                    break
                end

                if entry.Direction == "inbound" and age >= 0 then
                    return entry
                end
            end

            return nil
        end

        local function AddSignalToEpisode(episode, entry, event)
            if not istable(episode) or not istable(entry) then return false end

            episode.Signals = istable(episode.Signals) and episode.Signals or {}
            entry.ObservedSignals = istable(entry.ObservedSignals) and
                entry.ObservedSignals or {}

            for _, existing in ipairs(episode.Signals) do
                if istable(existing) and
                    existing.Channel == event.Channel and
                    existing.Token == event.Token then
                    return false
                end
            end

            if #episode.Signals >= API.Settings.MaximumSignalsPerEpisode then
                episode.TruncatedSignals = (episode.TruncatedSignals or 0) + 1
                return false
            end

            local signal = {
                Channel = event.Channel,
                Type = event.Type,
                Token = event.Token,
                Category = event.Category,
                Meaning = event.Meaning,
                At = event.At
            }

            episode.Signals[#episode.Signals + 1] = signal
            entry.ObservedSignals[#entry.ObservedSignals + 1] = CopySignal(signal)
            entry.SocialEpisodeId = episode.ID
            entry.LastSignalAt = event.At

            return true
        end

        -- Exposed for deterministic tests and diagnostics; callers should
        -- only add a signal after an episode has been created.
        API.AddSignalToEpisode = AddSignalToEpisode

        local function CreateEpisode(bot, state, speaker, event, now)
            local existingEntry = FindRecentInboundEntry(
                bot,
                state,
                speaker,
                now
            )

            local entry = existingEntry

            if not entry then
                local recorded, contact = Familiarity.RecordInteraction(
                    bot,
                    state,
                    speaker,
                    {
                        Direction = "inbound",
                        Kind = "social_expression",
                        Channel = event.Channel,
                        Detail = event.Channel .. ":" .. event.Token,
                        Result = "observed"
                    },
                    now
                )

                if not recorded or not istable(contact) or
                    not istable(contact.History) then
                    return nil, "familiarity_record_failed"
                end

                entry = contact.History[#contact.History]
            end

            if not istable(entry) then
                return nil, "familiarity_history_unavailable"
            end

            local episode = {
                ID = "sandbox_social_" ..
                    tostring(bot:EntIndex()) .. "_" ..
                    tostring(speaker:EntIndex()) .. "_" ..
                    tostring(math.floor(now * 1000)),
                Entity = speaker,
                EntityIndex = speaker:EntIndex(),
                StartedAt = tonumber(entry.At) or now,
                LastAt = now,
                Entry = entry,
                Signals = {},
                AdoptedExistingInteraction = existingEntry ~= nil
            }

            -- RecordObservedEvent adds the triggering signal after this
            -- constructor returns. Do not insert it here as well: doing so
            -- makes the caller's first insertion look like a duplicate.
            API.Statistics.EpisodesCreated =
                API.Statistics.EpisodesCreated + 1

            return episode
        end

        local function RecordObservedEvent(bot, state, event, now)
            local speaker = event.Speaker
            local social = API.EnsureState(bot, state)

            if not social or not IsValid(speaker) then
                return false, "observer_state_unavailable"
            end

            local speakerIndex = event.SpeakerIndex
            local episode = social.Episodes[speakerIndex]

            if not istable(episode) or
                episode.Entity ~= speaker or
                not API.ShouldMergeEpisode(episode.LastAt, event.At) then

                local newEpisode, reason = CreateEpisode(
                    bot,
                    state,
                    speaker,
                    event,
                    event.At
                )

                if not newEpisode then
                    social.Statistics.FamiliarityWriteFailures =
                        social.Statistics.FamiliarityWriteFailures + 1
                    API.Statistics.FamiliarityWriteFailures =
                        API.Statistics.FamiliarityWriteFailures + 1
                    return false, reason
                end

                episode = newEpisode
                social.Episodes[speakerIndex] = episode
            else
                if not istable(episode.Entry) then
                    return false, "episode_history_unavailable"
                end

                API.Statistics.EventsMerged =
                    API.Statistics.EventsMerged + 1
                social.Statistics.EventsMerged =
                    social.Statistics.EventsMerged + 1
            end

            local added = AddSignalToEpisode(episode, episode.Entry, event)

            episode.LastAt = event.At
            if added then
                social.Statistics.EventsObserved =
                    social.Statistics.EventsObserved + 1
                API.Statistics.EventsObserved =
                    API.Statistics.EventsObserved + 1
            end

            social.LastObserved = {
                Entity = speaker,
                Channel = event.Channel,
                Type = event.Type,
                Token = event.Token,
                Category = event.Category,
                Meaning = event.Meaning,
                At = event.At,
                EpisodeID = episode.ID
            }

            return added, added and "recorded" or "duplicate_in_episode"
        end

        --------------------------------------------------
        -- EVENT QUEUE PROCESSING
        --------------------------------------------------

        local function PrunePerBotState(social, now)
            for eventID, at in pairs(social.ProcessedEvents) do
                if now - (tonumber(at) or 0) >
                    API.Settings.ProcessedEventRetention then
                    social.ProcessedEvents[eventID] = nil
                end
            end

            for speakerIndex, episode in pairs(social.Episodes) do
                if not istable(episode) or
                    now - (tonumber(episode.LastAt) or 0) >
                        API.Settings.EpisodeRetention or
                    not IsValid(episode.Entity) then
                    social.Episodes[speakerIndex] = nil
                end
            end
        end

        function API.ProcessBot(bot, state, now)
            if not IsValid(bot) or not istable(state) then return nil end

            now = tonumber(now) or CurTime()

            local social = API.EnsureState(bot, state)
            if not social then return nil end

            PrunePerBotState(social, now)

            local eventCount = #API.Events
            if eventCount == 0 then
                social.EventCursor = 1
                return social
            end

            local index = social.EventCursor
            if index < 1 or index > eventCount then
                index = 1
            end

            local examined = 0
            local examinationLimit = math.min(
                API.Settings.MaximumEventsPerThink,
                eventCount
            )

            -- Each bot advances independently through the shared candidate
            -- queue. An event it cannot currently perceive does not block
            -- later candidates from being evaluated on subsequent Thinks.
            while examined < examinationLimit do
                local event = API.Events[index]
                examined = examined + 1

                index = index + 1
                if index > #API.Events then
                    index = 1
                end

                if not istable(event) or
                    not IsValid(event.Speaker) or
                    event.SpeakerIndex ~= event.Speaker:EntIndex() then
                    continue
                end

                if social.ProcessedEvents[event.ID] then
                    continue
                end

                local age = now - event.At

                if age > API.Settings.MaximumEventAge then
                    social.ProcessedEvents[event.ID] = now

                    if event.Channel == "gesture" then
                        social.Statistics.GestureEventsNotVisible =
                            social.Statistics.GestureEventsNotVisible + 1
                        API.Statistics.GestureEventsNotVisible =
                            API.Statistics.GestureEventsNotVisible + 1
                    else
                        social.Statistics.PhraseEventsNotHeard =
                            social.Statistics.PhraseEventsNotHeard + 1
                        API.Statistics.PhraseEventsNotHeard =
                            API.Statistics.PhraseEventsNotHeard + 1
                    end

                    continue
                end

                if age < 0 then continue end

                local observed = CanObserveEvent(
                    bot,
                    state,
                    event,
                    now
                )

                if observed then
                    RecordObservedEvent(
                        bot,
                        state,
                        event,
                        now
                    )

                    -- Once this observer has evaluated the event against its
                    -- own modality, do not retry it every Think if the
                    -- familiarity write failed or the signal was already
                    -- merged into the episode.
                    social.ProcessedEvents[event.ID] = now
                end
            end

            social.EventCursor = index
            return social
        end

        local function PruneGlobalQueues(now)
            if now - API.LastCandidatePrune < 0.5 then return end
            API.LastCandidatePrune = now

            local retained = {}

            for _, event in ipairs(API.Events) do
                if istable(event) and
                    now - (tonumber(event.At) or 0) <=
                        API.Settings.MaximumEventAge and
                    IsValid(event.Speaker) then
                    retained[#retained + 1] = event
                end
            end

            API.Events = retained

            for key, at in pairs(API.LastRawEventAt) do
                if now - (tonumber(at) or 0) > 2 then
                    API.LastRawEventAt[key] = nil
                end
            end
        end

        --------------------------------------------------
        -- DIAGNOSTICS
        --------------------------------------------------

        function API.GetStatus(bot, state, now)
            local social = API.EnsureState(bot, state)
            if not social then return nil end

            now = tonumber(now) or CurTime()

            local episodes = {}

            for _, episode in pairs(social.Episodes) do
                if istable(episode) and IsValid(episode.Entity) then
                    local signals = {}

                    for _, signal in ipairs(episode.Signals or {}) do
                        signals[#signals + 1] = CopySignal(signal)
                    end

                    episodes[#episodes + 1] = {
                        Target = episode.Entity:Nick(),
                        StartedAt = episode.StartedAt,
                        LastAt = episode.LastAt,
                        SignalCount = #signals,
                        AdoptedExistingInteraction =
                            episode.AdoptedExistingInteraction == true,
                        Signals = signals
                    }
                end
            end

            table.sort(episodes, function(a, b)
                return (a.LastAt or 0) > (b.LastAt or 0)
            end)

            while #episodes > API.Settings.MaximumRecentEpisodes do
                table.remove(episodes)
            end

            local lastObserved = nil

            if istable(social.LastObserved) then
                lastObserved = {
                    Target = IsValid(social.LastObserved.Entity) and
                        social.LastObserved.Entity:Nick() or "invalid",
                    Channel = social.LastObserved.Channel,
                    Type = social.LastObserved.Type,
                    Token = social.LastObserved.Token,
                    Category = social.LastObserved.Category,
                    Meaning = social.LastObserved.Meaning,
                    At = social.LastObserved.At
                }
            end

            return {
                Version = API.Version,
                Episodes = episodes,
                LastObserved = lastObserved,
                Statistics = table.Copy(social.Statistics)
            }
        end

        function API.RunSelfTest(firstBot, secondBot)
            local result = {
                Passed = 0,
                Failed = 0,
                Checks = {}
            }

            local function Check(name, passed, details)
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

            local wheelStandard = {
                "wave",
                "salute",
                "halt",
                "group",
                "forward",
                "disagree",
                "becon"
            }

            local recognizedStandard = 0

            for _, name in ipairs(wheelStandard) do
                local activity = API.GestureActivities[name]
                local signal = isnumber(activity) and
                    API.ClassifyTauntActivity(activity) or nil

                if istable(signal) and signal.Name == name then
                    recognizedStandard = recognizedStandard + 1
                end
            end

            Check(
                "All seven standard Z-City gesture-wheel outputs are classified",
                recognizedStandard == #wheelStandard,
                tostring(recognizedStandard) .. "/" .. tostring(#wheelStandard)
            )

            local point = API.ClassifyZManipAnimation("point")
            local insult = API.ClassifyZManipAnimation("fuckyou")
            local thumb = API.ClassifyZManipAnimation("thump_up")

            Check(
                "All three Z-Manip gesture-wheel outputs are classified",
                istable(point) and point.Name == "point" and
                    istable(insult) and insult.Name == "fuckyou" and
                    istable(thumb) and thumb.Name == "thumb_up",
                tostring(point and point.Name) .. "/" ..
                    tostring(insult and insult.Name) .. "/" ..
                    tostring(thumb and thumb.Name)
            )

            Check(
                "Non-social Z-Manip animations are ignored",
                API.ClassifyZManipAnimation("use") == nil and
                    API.ClassifyZManipAnimation("swimforward") == nil and
                    API.ClassifyZManipAnimation("interact") == nil,
                "World interaction and movement animations are not social gestures."
            )

            local greetingPhrase = API.ClassifyPhraseSound(
                "vo/npc/male01/hi01.wav"
            )

            local prefixedGreeting = API.ClassifyPhraseSound(
                "sound/vo/npc/male01/hi01.wav"
            )

            Check(
                "Random default greeting voice assets are identified",
                istable(greetingPhrase) and
                    greetingPhrase.Meaning == "greeting" and
                    istable(prefixedGreeting) and
                    prefixedGreeting.Meaning == "greeting",
                tostring(greetingPhrase and greetingPhrase.Meaning) .. "/" ..
                    tostring(prefixedGreeting and prefixedGreeting.Meaning)
            )

            local questionPhrase = API.ClassifyPhraseSound(
                "vo/npc/male01/question03.wav"
            )

            Check(
                "Random default phrase-bank output is classified by its asset",
                istable(questionPhrase) and
                    questionPhrase.Meaning == "question",
                questionPhrase and questionPhrase.Meaning or
                    "default phrase catalog unavailable"
            )

            local contextSample = istable(contextPhrases) and
                istable(contextPhrases[1]) and
                istable(contextPhrases[1].Cheer) and
                contextPhrases[1].Cheer[1] or nil

            local contextPhrase = contextSample and
                API.ClassifyPhraseSound(contextSample) or nil

            Check(
                "Random context phrases retain their source category",
                istable(contextPhrase) and
                    contextPhrase.Category == "context_phrase" and
                    contextPhrase.Meaning == "celebration_expression",
                contextPhrase and contextPhrase.Meaning or
                    "context phrase catalog unavailable"
            )

            local classPhrase = API.ClassifyPhraseSound(
                "mercenary/moving1.mp3"
            )

            Check(
                "Unmapped Z-City class voice assets remain unclassified",
                istable(classPhrase) and
                    classPhrase.Meaning == "unclassified_voice_phrase",
                classPhrase and classPhrase.Meaning or "not classified"
            )

            Check(
                "Unrelated player foley is not treated as a phrase",
                API.ClassifyPhraseSound(
                    "player/clothes_generic_foley_01.wav"
                ) == nil,
                "Non-voice sound is rejected."
            )

            local now = CurTime()

            local syntheticEpisode = {
                ID = "synthetic_episode",
                Signals = {}
            }
            local syntheticEntry = {}
            local syntheticSignal = {
                Channel = "gesture",
                Type = "gesture",
                Token = "wave",
                Category = "social_greeting",
                Meaning = "greeting",
                At = now
            }
            local firstSignalAdded = API.AddSignalToEpisode(
                syntheticEpisode,
                syntheticEntry,
                syntheticSignal
            )
            local duplicateSignalAdded = API.AddSignalToEpisode(
                syntheticEpisode,
                syntheticEntry,
                syntheticSignal
            )

            Check(
                "A new episode stores its first signal exactly once",
                firstSignalAdded and
                    not duplicateSignalAdded and
                    #syntheticEpisode.Signals == 1 and
                    #syntheticEntry.ObservedSignals == 1,
                tostring(#syntheticEpisode.Signals) .. "/" ..
                    tostring(#syntheticEntry.ObservedSignals)
            )

            Check(
                "Related outputs inside the episode window are merged",
                API.ShouldMergeEpisode(now - 1, now) and
                    not API.ShouldMergeEpisode(now - 2, now),
                tostring(API.Settings.MergeWindow) .. " seconds"
            )

            Check(
                "Duplicate sound/gesture callbacks have a short dedupe window",
                API.IsDuplicateSignal(now - 0.1, now) and
                    not API.IsDuplicateSignal(now - 1, now),
                tostring(API.Settings.DuplicateWindow) .. " seconds"
            )

            local firstState = API.CreateState()
            local secondState = API.CreateState()

            Check(
                "Per-bot social observation state is isolated",
                istable(firstState) and
                    istable(secondState) and
                    firstState ~= secondState and
                    firstState.Episodes ~= secondState.Episodes and
                    firstState.ProcessedEvents ~= secondState.ProcessedEvents,
                "Synthetic states do not share episode or event tables."
            )

            local firstBotState = IsValid(firstBot) and
                framework.GetBotState(firstBot) or nil
            local secondBotState = IsValid(secondBot) and
                framework.GetBotState(secondBot) or nil

            local firstSocial = istable(firstBotState) and
                API.EnsureState(firstBot, firstBotState) or nil
            local secondSocial = istable(secondBotState) and
                API.EnsureState(secondBot, secondBotState) or nil

            Check(
                "Managed bot observation state exists",
                istable(firstSocial),
                IsValid(firstBot) and firstBot:Nick() or
                    "No managed bot available."
            )

            Check(
                "Two managed bots do not share observation state",
                istable(firstSocial) and
                    istable(secondSocial) and
                    firstSocial ~= secondSocial and
                    firstSocial.Episodes ~= secondSocial.Episodes,
                IsValid(secondBot) and secondBot:Nick() or
                    "A second managed bot is required."
            )

            Check(
                "Observer validation uses independent visual and audio APIs",
                istable(framework.Perception) and
                    isfunction(Audio.GetState) and
                    isfunction(Familiarity.RecordInteraction),
                "Gesture visibility, per-bot hearing, and private familiarity are available."
            )

            Check(
                "Default and context phrase catalogs are populated",
                API.PhraseCatalogCounts.Default > 0 and
                    API.PhraseCatalogCounts.Context > 0,
                tostring(API.PhraseCatalogCounts.Default) .. "/" ..
                    tostring(API.PhraseCatalogCounts.Context)
            )

            Check(
                "Event queue and per-bot processing budgets are bounded",
                API.Settings.MaximumQueuedEvents > 0 and
                    API.Settings.MaximumEventsPerThink > 0 and
                    API.Settings.MaximumEventsPerThink <= API.Settings.MaximumQueuedEvents,
                tostring(API.Settings.MaximumEventsPerThink) .. "/" ..
                    tostring(API.Settings.MaximumQueuedEvents)
            )

            local hookTable = hook.GetTable() or {}
            local socialSignals = framework.SandboxSocialSignals

            Check(
                "Native gesture, phrase, and Z-Manip forwarding observers are installed",
                istable(hookTable.PlayerStartTaunt) and
                    istable(hookTable.EntityEmitSound) and
                    istable(hookTable.ZCAI_ZManipGesture) and
                    istable(socialSignals) and
                    socialSignals.ZManipObserverInstalled == true,
                "PlayerStartTaunt, EntityEmitSound, and the active Z-Manip forwarding bridge."
            )

            return result
        end

        --------------------------------------------------
        -- BOT LIFECYCLE
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotSpawn = function(module, bot, state)
            local social = API.EnsureState(bot, state)
            if social then
                social.Episodes = {}
                social.ProcessedEvents = {}
                social.EventCursor = 1
                social.LastObserved = nil
            end
        end

        self.OnBotDeath = function(module, bot, state)
            local social = API.EnsureState(bot, state)
            if social then
                social.Episodes = {}
                social.ProcessedEvents = {}
                social.EventCursor = 1
            end
        end

        self.OnBotRemoved = function(module, bot, state)
            if istable(state) then
                state.sandboxSocialPerception = nil
            end
        end

        self.OnBotThink = function(module, bot, state)
            if framework.ActiveModeID ~= "sandbox" then return end
            if not framework.CanBotAct(bot) then return end

            local now = CurTime()
            API.ProcessBot(bot, state, now)
            PruneGlobalQueues(now)
        end

        --------------------------------------------------
        -- CONSOLE COMMANDS
        --------------------------------------------------

        concommand.Add("zcity_ai_sandbox_social_perception", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SANDBOX SOCIAL PERCEPTION ==========")
            Log("Version: " .. API.Version)
            Log("Queued events: " .. #API.Events)
            Log("Phrase catalog - default/context: " ..
                API.PhraseCatalogCounts.Default .. "/" ..
                API.PhraseCatalogCounts.Context)
            Log("Gesture wheel outputs: " .. #API.GestureWheel)

            for bot, state in pairs(framework.Bots) do
                if not IsValid(bot) then continue end

                local status = API.GetStatus(bot, state)
                if not status then continue end

                Log("----------------------------------------------")
                Log("Bot: " .. bot:Nick())
                Log("Recent interaction episodes: " .. #status.Episodes)

                if status.LastObserved then
                    Log("Last observed: " ..
                        tostring(status.LastObserved.Target) ..
                        " | " .. tostring(status.LastObserved.Channel) ..
                        " | " .. tostring(status.LastObserved.Token) ..
                        " | meaning: " .. tostring(status.LastObserved.Meaning))
                end

                for _, episode in ipairs(status.Episodes) do
                    Log("Episode with " .. episode.Target ..
                        " | signals: " .. episode.SignalCount ..
                        " | adopted existing interaction: " ..
                        tostring(episode.AdoptedExistingInteraction))

                    for _, signal in ipairs(episode.Signals) do
                        Log("  " .. tostring(signal.Channel) ..
                            ":" .. tostring(signal.Token) ..
                            " | " .. tostring(signal.Meaning))
                    end
                end

                Log("Observed/created/merged: " ..
                    status.Statistics.EventsObserved .. "/" ..
                    status.Statistics.EpisodesCreated .. "/" ..
                    status.Statistics.EventsMerged)
                Log("Not visible/not heard/write failures: " ..
                    status.Statistics.GestureEventsNotVisible .. "/" ..
                    status.Statistics.PhraseEventsNotHeard .. "/" ..
                    status.Statistics.FamiliarityWriteFailures)
            end

            Log("----------------------------------------------")
            Log("Raw gestures/phrases queued: " ..
                API.Statistics.RawGestureEvents .. "/" ..
                API.Statistics.RawPhraseEvents)
            Log("Events queued/dropped/duplicate: " ..
                API.Statistics.EventsQueued .. "/" ..
                API.Statistics.EventsDropped .. "/" ..
                API.Statistics.DuplicateRawEvents)
            Log("Per-bot observations/episodes/merges: " ..
                API.Statistics.EventsObserved .. "/" ..
                API.Statistics.EpisodesCreated .. "/" ..
                API.Statistics.EventsMerged)
            Log("==============================================")
        end)

        concommand.Add("zcity_ai_sandbox_social_perception_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}

            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            local result = API.RunSelfTest(bots[1], bots[2])

            Log("========== SANDBOX SOCIAL PERCEPTION TEST ==========")

            for _, check in ipairs(result.Checks) do
                Log(
                    "[" .. (check.Passed and "PASS" or "FAIL") .. "] " ..
                    check.Name .. " - " .. check.Details
                )
            end

            Log("Checks: " .. #result.Checks ..
                " | passed: " .. result.Passed ..
                " | failed: " .. result.Failed)
            Log("=====================================================")
        end)

        concommand.Add("zcity_ai_sandbox_social_perception_rebuild", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local counts = API.RebuildPhraseCatalog()
            Log("Phrase catalog rebuilt. Default/context: " ..
                counts.Default .. "/" .. counts.Context)
        end)

        Log("Sandbox social perception v" .. API.Version .. " initialized.")
        Log("Randomized Z-City gesture and phrase outputs are observed per bot.")
        Log("Gesture observations require visibility; phrase observations require per-bot audio confirmation.")
        Log("Unclassified expressions are remembered without changing disposition or triggering replies.")

        return true
    end
})
