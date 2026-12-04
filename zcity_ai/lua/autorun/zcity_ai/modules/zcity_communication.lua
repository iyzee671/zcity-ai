--[[
    ZCAI - Z-City Social Communication Bridge
    Version: 1.1.0

    Server-side bridge from generic ZCAI social intent to Z-City's
    native phrase and gesture systems.

    Standard gestures use Player:DoAnimationEvent so the server sends
    the player animation event. Z-City's PlayerStartTaunt hook is also
    invoked to apply its taunt state flags and cleanup behavior.

    Custom Z-Manip gestures use hg.RunZManipAnim, the same server-side
    animation dispatcher used by Z-City's hand-gesture command.

    Phrases use Z-City's phrase tables, validation/replacement hooks,
    character entity, sound levels, voice pitch and cooldown fields.
    The client-only hg_phrase console command is not used: Player:ConCommand
    does not execute commands on fakeclients.
]]

if not SERVER then return end

ZCAI.RegisterModule("zcity_communication", {

    Priority = 34,

    Dependencies = {
        "bot_management"
    },

    Initialize = function(self, framework)

        local API = {}

        API.Version = "1.1.0"

        API.Statistics = {
            GesturesAttempted = 0,
            GesturesPlayed = 0,
            PhrasesAttempted = 0,
            PhrasesPlayed = 0,
            Rejected = 0,
            Failures = 0,
            FollowUpsAttempted = 0,
            FollowUpsPlayed = 0
        }

        framework.ZCityCommunication = API

        local STANDARD_GESTURES = {
            wave = ACT_GMOD_GESTURE_WAVE,
            salute = ACT_GMOD_TAUNT_SALUTE,
            halt = ACT_SIGNAL_HALT,
            group = ACT_SIGNAL_GROUP,
            forward = ACT_SIGNAL_FORWARD,
            disagree = ACT_GMOD_GESTURE_DISAGREE,
            becon = ACT_GMOD_GESTURE_BECON,
            agree = ACT_GMOD_GESTURE_AGREE
        }

        local CUSTOM_GESTURES = {
            point = "point",
            fuckyou = "fuckyou",
            thumb_up = "thump_up"
        }

        local function IsReady(bot)
            return IsValid(bot) and
                bot:IsPlayer() and
                bot:Alive() and
                not framework.IsFaked(bot)
        end

        local function GetPlayerClass(bot)
            if not IsValid(bot) or not isfunction(bot.GetPlayerClass) then
                return nil
            end

            local success, playerClass = pcall(bot.GetPlayerClass, bot)
            if success and istable(playerClass) then
                return playerClass
            end

            return nil
        end

        local function CanUseGestures(bot)
            local playerClass = GetPlayerClass(bot)

            if playerClass and playerClass.CanUseGestures == false then
                return false, "player_class_disallows_gestures"
            end

            return true
        end

        local function CanSpeak(bot)
            if not IsReady(bot) then
                return false, "bot_unavailable"
            end

            if (bot.phrCld or 0) > CurTime() then
                return false, "phrase_cooldown"
            end

            local organism = bot.organism

            if not istable(organism) then
                return false, "organism_unavailable"
            end

            if organism.otrub or organism.holdingbreath then
                return false, "organism_unable_to_speak"
            end

            if organism.o2 and tonumber(organism.o2[1]) and organism.o2[1] < 15 then
                return false, "insufficient_oxygen"
            end

            if bot:WaterLevel() >= 3 then
                return false, "underwater"
            end

            if isfunction(hook.Run) then
                local success, rejected = pcall(
                    hook.Run,
                    "HG_CanDoPhrase",
                    bot,
                    "hg_phrase",
                    {}
                )

                if not success then
                    return false, "phrase_validation_error"
                end

                if rejected then
                    return false, "phrase_rejected_by_zcity"
                end
            end

            return true
        end

        local function GetCurrentCharacter(bot)
            if istable(hg) and isfunction(hg.GetCurrentCharacter) then
                local success, character = pcall(hg.GetCurrentCharacter, bot)

                if success and IsValid(character) then
                    return character
                end
            end

            return bot
        end

        local function PlayPhraseSound(
            bot,
            soundPath,
            classPhrase,
            overrideMuffled,
            overridePitch
        )
            if not IsReady(bot) or not isstring(soundPath) or soundPath == "" then
                return false, "invalid_phrase"
            end

            local character = GetCurrentCharacter(bot)
            if not IsValid(character) then
                return false, "character_unavailable"
            end

            local muffled
            if isbool(overrideMuffled) then
                muffled = overrideMuffled
            else
                muffled = bot.armors and bot.armors["face"] == "mask2" or false
            end

            local voicePitch = tonumber(bot.VoicePitch) or 100
            local soundLevel = classPhrase and
                (muffled and 75 or 85) or
                (muffled and 65 or 75)

            local duration = 0
            local durationKnown = false

            if isfunction(SoundDuration) then
                local success, result = pcall(SoundDuration, soundPath)
                if success and isnumber(result) then
                    duration = result
                    durationKnown = true
                end
            end

            -- The normal Z-City phrase handler rejects missing/invalid
            -- default voice files. Class phrase banks instead use a short
            -- fixed cooldown because their files are commonly MP3/OGG.
            if not classPhrase and durationKnown and duration <= 0 then
                return false, "invalid_sound_duration"
            end

            local dsp = overridePitch and 56 or muffled and 14 or 0

            local success, err = pcall(
                character.EmitSound,
                character,
                soundPath,
                soundLevel,
                voicePitch,
                1,
                CHAN_AUTO,
                0,
                dsp
            )

            if not success then
                API.Statistics.Failures = API.Statistics.Failures + 1
                return false, tostring(err)
            end

            if classPhrase then
                bot.phrCld = CurTime() + 2
            elseif string.find(soundPath, "%.ogg") then
                bot.phrCld = CurTime() + 1
            else
                bot.phrCld = CurTime() + math.max(duration, 0.1)
            end

            bot.lastPhr = soundPath

            return true, soundPath
        end

        local function GetPhraseGender(bot)
            if isfunction(ThatPlyIsFemale) then
                local success, female = pcall(ThatPlyIsFemale, bot)
                if success and female == true then
                    return 2
                end
            end

            return 1
        end

        local function BuildDefaultGreeting(bot)
            if not istable(phrases) then
                return nil, "phrase_tables_unavailable"
            end

            local phraseSet = phrases[GetPhraseGender(bot)]
            if not istable(phraseSet) then
                return nil, "gender_phrase_set_unavailable"
            end

            for _, entry in ipairs(phraseSet) do
                if istable(entry) and
                    isstring(entry[1]) and
                    string.match(entry[1], "/hi$") then

                    local minimum = math.max(tonumber(entry[3]) or 1, 1)
                    local maximum = math.max(tonumber(entry[4]) or minimum, minimum)
                    local variant = math.random(minimum, maximum)
                    local prefix = variant < 10 and "0" or ""

                    return entry[1] .. prefix .. variant .. (entry[2] or ".wav")
                end
            end

            return nil, "greeting_phrase_not_found"
        end

        -- Mirrors the normal random selection performed by Z-City's
        -- client-side hg_phrase command, but plays the selected line on the
        -- server for a fakeclient. Player:ConCommand cannot send the
        -- client-side hg_phrase network request for a managed bot.
        local function BuildDefaultRandomPhrase(bot)
            if not istable(phrases) then
                return nil, "phrase_tables_unavailable"
            end

            local phraseSet = phrases[GetPhraseGender(bot)]
            if not istable(phraseSet) or #phraseSet == 0 then
                return nil, "gender_phrase_set_unavailable"
            end

            local organism = bot.organism
            local brainImpaired = istable(organism) and
                tonumber(organism.brain) and organism.brain > 0.1

            local phraseIndex = math.random(#phraseSet)
            if brainImpaired and #phraseSet >= 5 then
                phraseIndex = 5
            end

            local entry = phraseSet[phraseIndex]
            if not istable(entry) or not isstring(entry[1]) then
                return nil, "random_phrase_entry_unavailable"
            end

            local minimum = math.max(tonumber(entry[3]) or 1, 1)
            local maximum = math.max(tonumber(entry[4]) or minimum, minimum)
            local variant = math.random(minimum, maximum)

            if brainImpaired then
                variant = math.Clamp(math.random(1, 2), minimum, maximum)
            end

            local prefix = variant < 10 and "0" or ""
            return entry[1] .. prefix .. variant .. (entry[2] or ".wav")
        end

        function API.GetCapabilities()
            return {
                StandardGestures = true,
                CustomZManipGestures = istable(hg) and isfunction(hg.RunZManipAnim),
                DefaultPhrasePlayback = istable(phrases),
                RandomPhrasePlayback = istable(phrases),
                ContextPhrasePlayback = istable(contextPhrases)
            }
        end

        function API.PerformGesture(bot, gesture)
            API.Statistics.GesturesAttempted = API.Statistics.GesturesAttempted + 1

            if not IsReady(bot) then
                API.Statistics.Rejected = API.Statistics.Rejected + 1
                return false, "bot_unavailable"
            end

            if not isstring(gesture) then
                return false, "invalid_gesture"
            end

            gesture = string.lower(string.Trim(gesture))

            local allowed, reason = CanUseGestures(bot)
            if not allowed then
                API.Statistics.Rejected = API.Statistics.Rejected + 1
                return false, reason
            end

            if (bot.handGestureCD or 0) > CurTime() then
                API.Statistics.Rejected = API.Statistics.Rejected + 1
                return false, "gesture_cooldown"
            end

            local customName = CUSTOM_GESTURES[gesture]

            if customName then
                if not istable(hg) or not isfunction(hg.RunZManipAnim) then
                    return false, "zmanip_animation_api_unavailable"
                end

                -- This is the server-side operation performed by
                -- hg_hand_gesture for the same gesture token. We call the
                -- underlying dispatcher directly instead of asking the
                -- fakeclient to execute a console command.
                local success, err = pcall(
                    hg.RunZManipAnim,
                    bot,
                    customName,
                    false
                )

                if not success then
                    API.Statistics.Failures = API.Statistics.Failures + 1
                    return false, tostring(err)
                end

                bot.handGestureCD = CurTime() + 2
                API.Statistics.GesturesPlayed = API.Statistics.GesturesPlayed + 1
                return true, customName
            end

            local activity = STANDARD_GESTURES[gesture]
            if not isnumber(activity) then
                return false, "unsupported_gesture"
            end

            if not isfunction(bot.DoAnimationEvent) then
                return false, "animation_event_api_unavailable"
            end

            local success, err = pcall(
                bot.DoAnimationEvent,
                bot,
                activity
            )

            if not success then
                API.Statistics.Failures = API.Statistics.Failures + 1
                return false, tostring(err)
            end

            -- Z-City uses PlayerStartTaunt to set its networked taunt state
            -- (left-hand flag, current activity and timed cleanup).
            if isfunction(hook.Run) then
                pcall(
                    hook.Run,
                    "PlayerStartTaunt",
                    bot,
                    activity,
                    1.5
                )
            end

            bot.handGestureCD = CurTime() + 2

            if (bot.NextFoley or 0) < CurTime() then
                local foley = "player/clothes_generic_foley_0" .. math.random(5) .. ".wav"
                pcall(bot.EmitSound, bot, foley, 55)
                bot.NextFoley = CurTime() + 1
            end

            API.Statistics.GesturesPlayed = API.Statistics.GesturesPlayed + 1
            return true, gesture
        end

        function API.Speak(bot, phraseKind)
            API.Statistics.PhrasesAttempted = API.Statistics.PhrasesAttempted + 1

            local allowed, reason = CanSpeak(bot)
            if not allowed then
                API.Statistics.Rejected = API.Statistics.Rejected + 1
                return false, reason
            end

            phraseKind = isstring(phraseKind) and string.lower(phraseKind) or "greeting"
            if phraseKind ~= "greeting" and phraseKind ~= "random" then
                return false, "unsupported_phrase_kind"
            end

            local soundPath
            local isClassPhrase = false
            local overrideMuffled = nil
            local overridePitch = nil

            -- Z-City's special player classes have their own normal voice banks.
            if istable(hg) and isfunction(hg.GetPlayerClassPhrases) then
                local classSuccess, classPhrases = pcall(
                    hg.GetPlayerClassPhrases,
                    bot,
                    "normal"
                )

                if classSuccess and istable(classPhrases) and #classPhrases > 0 then
                    soundPath = classPhrases[math.random(#classPhrases)]
                    isClassPhrase = true
                end
            end

            if not soundPath then
                local reasonText

                if phraseKind == "greeting" then
                    soundPath, reasonText = BuildDefaultGreeting(bot)
                else
                    soundPath, reasonText = BuildDefaultRandomPhrase(bot)
                end

                if not soundPath then
                    API.Statistics.Failures = API.Statistics.Failures + 1
                    return false, reasonText
                end

                -- Respect Z-City phrase replacement hooks (player class,
                -- equipment and other server-side voice customizations).
                if isfunction(hook.Run) then
                    local hookSuccess, overridePlayer, overridePhrase, muffledValue, pitchValue = pcall(
                        hook.Run,
                        "HG_ReplacePhrase",
                        bot,
                        soundPath,
                        false,
                        nil
                    )

                    if hookSuccess and overridePlayer ~= nil then
                        if isstring(overridePhrase) then
                            soundPath = overridePhrase
                        end

                        overrideMuffled = muffledValue
                        overridePitch = pitchValue
                    elseif not hookSuccess then
                        API.Statistics.Failures = API.Statistics.Failures + 1
                        return false, "phrase_replacement_hook_error"
                    end
                end
            end

            local success, result = PlayPhraseSound(
                bot,
                soundPath,
                isClassPhrase,
                overrideMuffled,
                overridePitch
            )
            if not success then
                API.Statistics.Failures = API.Statistics.Failures + 1
                return false, result
            end

            API.Statistics.PhrasesPlayed = API.Statistics.PhrasesPlayed + 1
            return true, result
        end

        function API.Greet(bot)
            local gestureSuccess, gestureResult = API.PerformGesture(bot, "wave")
            local phraseSuccess, phraseResult = API.Speak(bot, "greeting")

            return {
                GesturePlayed = gestureSuccess == true,
                GestureResult = gestureResult,
                PhrasePlayed = phraseSuccess == true,
                PhraseResult = phraseResult,
                AnyPlayed = gestureSuccess == true or phraseSuccess == true
            }
        end

        -- A short, one-shot conversational continuation after the initial
        -- wave/"hi". The phrase uses the same random phrase bank as
        -- hg_phrase; the gesture uses the hg_hand_gesture thumb_up token.
        function API.SocialFollowUp(bot)
            API.Statistics.FollowUpsAttempted =
                (API.Statistics.FollowUpsAttempted or 0) + 1

            local phraseSuccess, phraseResult = API.Speak(bot, "random")
            local gestureSuccess, gestureResult = API.PerformGesture(bot, "thumb_up")

            local played = phraseSuccess == true or gestureSuccess == true
            if played then
                API.Statistics.FollowUpsPlayed =
                    (API.Statistics.FollowUpsPlayed or 0) + 1
            end

            return {
                PhrasePlayed = phraseSuccess == true,
                PhraseResult = phraseResult,
                GesturePlayed = gestureSuccess == true,
                GestureResult = gestureResult,
                AnyPlayed = played
            }
        end

        function API.GetStatus()
            return {
                Version = API.Version,
                Capabilities = API.GetCapabilities(),
                Statistics = table.Copy(API.Statistics)
            }
        end

        concommand.Add("zcity_ai_communication", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local status = API.GetStatus()

            framework.Log("[COMMUNICATION] Z-City social communication bridge")
            framework.Log("Version: " .. status.Version)
            framework.Log("Standard gestures: " .. tostring(status.Capabilities.StandardGestures))
            framework.Log("Custom Z-Manip gestures: " .. tostring(status.Capabilities.CustomZManipGestures))
            framework.Log("Default phrase playback: " .. tostring(status.Capabilities.DefaultPhrasePlayback))
            framework.Log("Random hg_phrase-style playback: " .. tostring(status.Capabilities.RandomPhrasePlayback))
            framework.Log("Context phrase playback: " .. tostring(status.Capabilities.ContextPhrasePlayback))
            framework.Log("Gestures attempted/played: " ..
                status.Statistics.GesturesAttempted .. "/" ..
                status.Statistics.GesturesPlayed)
            framework.Log("Phrases attempted/played: " ..
                status.Statistics.PhrasesAttempted .. "/" ..
                status.Statistics.PhrasesPlayed)
            framework.Log("Rejected: " .. status.Statistics.Rejected ..
                " | failures: " .. status.Statistics.Failures)
            framework.Log("Social follow-ups attempted/played: " ..
                tostring(status.Statistics.FollowUpsAttempted or 0) .. "/" ..
                tostring(status.Statistics.FollowUpsPlayed or 0))
        end)

        framework.Log("[COMMUNICATION] Z-City phrase and gesture bridge initialized.")
        framework.Log("[COMMUNICATION] Fakeclient-safe server execution enabled.")
        return true
    end
})
