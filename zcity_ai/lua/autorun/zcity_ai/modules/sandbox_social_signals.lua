--[[
    ZCAI - Sandbox Social Signal Perception
    Version: 0.1.3

    Observes a small, deliberately conservative subset of Z-City's native
    social signals from human players:
      - Standard wave gestures through PlayerStartTaunt
      - Explicit Z-City thumb_up gestures through hg.RunZManipAnim
      - Greeting voice lines whose sound assets use the /hiNN.wav pattern

    Signals are accepted separately by each managed bot. A signal must be
    visible, nearby, and directed toward that observer. Random voice lines,
    unrelated gestures, and signals from managed bots are not interpreted
    as greetings.

    Responses:
      - wave / vocal greeting -> Z-City wave + greeting phrase
      - thumb_up -> Z-City thumb_up gesture

    Responses do not change disposition, trust, reputation, or team state.
    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("sandbox_social_signals", {

    Priority = 62,

    Dependencies = {
        "bot_management",
        "perception",
        "social_relationships",
        "sandbox_cognition",
        "sandbox_familiarity",
        "zcity_communication"
    },

    Initialize = function(self, framework)

        local Social = framework.SocialRelationships
        local Familiarity = framework.SandboxFamiliarity
        local Communication = framework.ZCityCommunication

        if not istable(Social) or
            not isfunction(Social.GetDisposition) or
            not istable(Familiarity) or
            not isfunction(Familiarity.RecordInteraction) or
            not isfunction(Familiarity.RecordResponse) or
            not istable(Communication) or
            not isfunction(Communication.Greet) or
            not isfunction(Communication.PerformGesture) then

            framework.Log("[SANDBOX SIGNALS] Required social or communication API unavailable.")
            return false
        end

        local API = {}

        API.Version = "0.1.3"

        API.Settings = {
            MaximumDistance = 900,
            ObserverFacingDot = 0.10,
            SpeakerFacingDot = 0.35,
            MaximumPerceptionAge = 1.5,
            ResponseDelay = 0.55,
            ResponseCooldown = 20,
            MergeWindow = 1.5,
            PendingLifetime = 10,
            MaximumPendingPerBot = 6
        }

        API.Statistics = {
            TauntEvents = 0,
            ZManipEvents = 0,
            VoiceEvents = 0,
            GreetingSignals = 0,
            AcknowledgementSignals = 0,
            RejectedNotVisible = 0,
            RejectedDirection = 0,
            RejectedCooldown = 0,
            ResponsesAttempted = 0,
            ResponsesCompleted = 0,
            ResponsesFailed = 0,
            ResponsesExpired = 0,
            CooldownDeferrals = 0,
            CooldownTimeouts = 0,
            CooldownSuppressedSignals = 0
        }

        framework.SandboxSocialSignals = API

        local function Log(message)
            framework.Log("[SANDBOX SIGNALS] " .. tostring(message))
        end

        local function IsManagedBot(entity)
            return IsValid(entity) and
                istable(framework.Bots) and
                framework.Bots[entity] ~= nil
        end

        local function GetObservation(bot, target, state)
            local perception = state and state.perception
            if not istable(perception) or
                not istable(perception.NearbyPlayers) then
                return nil
            end

            local lastScan = tonumber(perception.LastScan) or 0
            if CurTime() - lastScan > API.Settings.MaximumPerceptionAge then
                return nil
            end

            for _, record in ipairs(perception.NearbyPlayers) do
                if istable(record) and
                    record.Entity == target and
                    record.Visible == true and
                    IsValid(record.Entity) then
                    return record
                end
            end

            return nil
        end

        local function DotToward(observer, target)
            if not IsValid(observer) or not IsValid(target) then
                return nil
            end

            local origin = observer:EyePos()
            local destination = target:WorldSpaceCenter()
            local direction = destination - origin

            if direction:LengthSqr() <= 1 then
                return 1
            end

            direction:Normalize()
            return observer:EyeAngles():Forward():Dot(direction)
        end

        function API.ParseGreetingSound(soundName)
            if not isstring(soundName) then return nil end

            local normalized = string.lower(string.Trim(soundName))
            if normalized == "" then return nil end

            if string.match(normalized, "/hi%d*%.wav$") or
                string.match(normalized, "/hi%d*%.ogg$") or
                string.match(normalized, "/hi%d*%.mp3$") then
                return "greeting"
            end

            return nil
        end

        function API.ClassifyTauntActivity(activity)
            if isnumber(ACT_GMOD_GESTURE_WAVE) and
                activity == ACT_GMOD_GESTURE_WAVE then
                return "greeting"
            end

            return nil
        end

        function API.ClassifyZManipAnimation(animation)
            if not isstring(animation) then return nil end

            local normalized = string.lower(string.Trim(animation))
            if normalized == "thump_up" or normalized == "thumb_up" then
                return "acknowledgement"
            end

            return nil
        end

        function API.ShouldAcceptSignal(now, lastRespondedAt)
            now = tonumber(now)
            lastRespondedAt = tonumber(lastRespondedAt) or 0

            if not now then return false end
            return now - lastRespondedAt >= API.Settings.ResponseCooldown
        end

        local function IsDirectedAtBot(bot, speaker)
            local speakerDot = DotToward(speaker, bot)
            local observerDot = DotToward(bot, speaker)

            if not isnumber(speakerDot) or not isnumber(observerDot) then
                return false, "direction_unavailable"
            end

            if speakerDot < API.Settings.SpeakerFacingDot or
                observerDot < API.Settings.ObserverFacingDot then
                return false, "not_directed_at_observer"
            end

            return true
        end

        local function GetBotState(bot)
            if not IsValid(bot) or not isfunction(framework.GetBotState) then
                return nil
            end

            return framework.GetBotState(bot)
        end

        function API.CreateState()
            return {
                Schema = 1,
                Pending = {},
                LastResponded = {},
                LastSignalAt = {},
                LastObservedSignals = {},
                LastSignal = nil,
                LastResponse = nil,
                Statistics = {
                    SignalsReceived = 0,
                    SignalsMerged = 0,
                    SignalsRejected = 0,
                    ResponsesAttempted = 0,
                    ResponsesCompleted = 0,
                    ResponsesFailed = 0,
                    ResponsesExpired = 0,
                    CooldownDeferrals = 0,
                    CooldownTimeouts = 0,
                    CooldownSuppressedSignals = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.sandboxSocialSignals) or
                state.sandboxSocialSignals.Schema ~= 1 then
                state.sandboxSocialSignals = API.CreateState()
            end

            local signals = state.sandboxSocialSignals
            signals.Statistics = istable(signals.Statistics) and signals.Statistics or {}
            signals.LastObservedSignals = istable(signals.LastObservedSignals) and
                signals.LastObservedSignals or {}
            signals.Statistics.CooldownDeferrals =
                signals.Statistics.CooldownDeferrals or 0
            signals.Statistics.CooldownTimeouts =
                signals.Statistics.CooldownTimeouts or 0
            signals.Statistics.CooldownSuppressedSignals =
                signals.Statistics.CooldownSuppressedSignals or 0
            return signals
        end

        -- Calculate when the communication channels required by a signal
        -- are both ready. A greeting needs phrase and gesture channels;
        -- a thumb-up acknowledgement needs only the gesture channel.
        function API.GetCooldownWait(kind, gestureReadyAt, phraseReadyAt, now)
            now = tonumber(now) or CurTime()

            local readyAt = math.max(now, tonumber(gestureReadyAt) or 0)

            if kind == "greeting" then
                readyAt = math.max(readyAt, tonumber(phraseReadyAt) or 0)
            end

            return math.max(0, readyAt - now)
        end

        local function QueueForBot(bot, state, speaker, signalKind, channel, detail, now)
            if not IsValid(bot) or
                not IsValid(speaker) or
                bot == speaker or
                not bot:Alive() or
                not speaker:Alive() then
                return false, "invalid_actor"
            end

            if not GetObservation(bot, speaker, state) then
                API.Statistics.RejectedNotVisible =
                    API.Statistics.RejectedNotVisible + 1
                return false, "speaker_not_visible"
            end

            local distance = bot:GetPos():Distance(speaker:GetPos())
            if distance > API.Settings.MaximumDistance then
                return false, "speaker_too_far"
            end

            local directed, directionReason = IsDirectedAtBot(bot, speaker)
            if not directed then
                API.Statistics.RejectedDirection =
                    API.Statistics.RejectedDirection + 1
                return false, directionReason
            end

            local disposition = Social.GetDisposition(bot, speaker)
            if disposition == "enemy" or disposition == "hostile" then
                return false, "hostile_disposition"
            end

            local signals = API.EnsureState(bot, state)
            if not signals then
                return false, "observer_state_unavailable"
            end

            local speakerIndex = speaker:EntIndex()

            -- Merge a multi-channel greeting (for example, wave plus "hi")
            -- into one encounter when the bot already has a pending reply.
            local existing = signals.Pending[speakerIndex]
            if istable(existing) and existing.Entity == speaker then
                if now - (existing.LastSignalAt or existing.QueuedAt) <=
                    API.Settings.MergeWindow then

                    existing.LastSignalAt = now
                    existing.SignalCount = (existing.SignalCount or 1) + 1
                    existing.Detail = detail or existing.Detail

                    if signalKind == "greeting" then
                        existing.Kind = "greeting"
                        existing.Channel = channel
                    end

                    signals.LastObservedSignals[speakerIndex] = {
                        Entity = speaker,
                        Kind = signalKind,
                        Channel = channel,
                        At = now
                    }

                    signals.Statistics.SignalsMerged =
                        signals.Statistics.SignalsMerged + 1
                    return true, "merged"
                end
            end

            -- When the response cooldown is active there may be no pending
            -- reply to merge against. Deduplicate same-category events here
            -- so a single wave and its voice line do not count twice.
            local previousObserved = signals.LastObservedSignals[speakerIndex]
            if istable(previousObserved) and
                previousObserved.Entity == speaker and
                previousObserved.Kind == signalKind and
                now - (previousObserved.At or 0) <= API.Settings.MergeWindow then

                previousObserved.At = now
                previousObserved.Channel = channel
                signals.Statistics.SignalsMerged =
                    signals.Statistics.SignalsMerged + 1
                return true, "merged_observation"
            end

            signals.LastObservedSignals[speakerIndex] = {
                Entity = speaker,
                Kind = signalKind,
                Channel = channel,
                At = now
            }

            signals.LastSignalAt[speakerIndex] = now
            signals.LastSignal = {
                Entity = speaker,
                Kind = signalKind,
                Channel = channel,
                Detail = detail,
                At = now
            }

            signals.Statistics.SignalsReceived =
                signals.Statistics.SignalsReceived + 1

            if signalKind == "greeting" then
                API.Statistics.GreetingSignals =
                    API.Statistics.GreetingSignals + 1
            else
                API.Statistics.AcknowledgementSignals =
                    API.Statistics.AcknowledgementSignals + 1
            end

            -- Record the cue once it has passed this bot's observation,
            -- direction, distance, and disposition checks. A response
            -- cooldown may prevent a reply, but it does not erase the fact
            -- that the bot noticed the interaction.
            Familiarity.RecordInteraction(
                bot,
                state,
                speaker,
                {
                    Direction = "inbound",
                    Kind = signalKind,
                    Channel = channel,
                    Detail = detail,
                    Result = "observed"
                },
                now
            )

            local previousResponse = signals.LastResponded[speakerIndex]
            if istable(previousResponse) and
                previousResponse.Entity == speaker and
                not API.ShouldAcceptSignal(now, previousResponse.At) then

                API.Statistics.RejectedCooldown =
                    API.Statistics.RejectedCooldown + 1
                API.Statistics.CooldownSuppressedSignals =
                    API.Statistics.CooldownSuppressedSignals + 1
                signals.Statistics.CooldownSuppressedSignals =
                    signals.Statistics.CooldownSuppressedSignals + 1

                return true, "observed_response_cooldown"
            end

            if table.Count(signals.Pending) >= API.Settings.MaximumPendingPerBot then
                return true, "observed_pending_capacity"
            end

            signals.Pending[speakerIndex] = {
                Entity = speaker,
                EntityIndex = speakerIndex,
                Kind = signalKind,
                Channel = channel,
                Detail = detail,
                QueuedAt = now,
                LastSignalAt = now,
                DueAt = now + API.Settings.ResponseDelay,
                ExpiresAt = now + API.Settings.PendingLifetime,
                CooldownDeferrals = 0,
                SignalCount = 1
            }

            return true, "queued"
        end

        function API.ReceiveSignal(speaker, signalKind, channel, detail, now)
            if framework.ActiveModeID ~= "sandbox" then
                return 0
            end

            if not IsValid(speaker) or
                not speaker:IsPlayer() or
                not speaker:Alive() or
                IsManagedBot(speaker) then
                return 0
            end

            if signalKind ~= "greeting" and
                signalKind ~= "acknowledgement" then
                return 0
            end

            now = tonumber(now) or CurTime()

            local delivered = 0

            for bot, state in pairs(framework.Bots or {}) do
                if not IsValid(bot) or
                    bot == speaker or
                    not istable(state) or
                    not framework.CanBotAct(bot) then
                    continue
                end

                local success = QueueForBot(
                    bot,
                    state,
                    speaker,
                    signalKind,
                    channel,
                    detail,
                    now
                )

                if success then
                    delivered = delivered + 1
                else
                    local signals = API.EnsureState(bot, state)
                    if signals then
                        signals.Statistics.SignalsRejected =
                            signals.Statistics.SignalsRejected + 1
                    end
                end
            end

            return delivered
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

        local function OnPlayerStartTaunt(speaker, activity, length)
            if not IsValid(speaker) or not speaker:IsPlayer() then return end

            API.Statistics.TauntEvents = API.Statistics.TauntEvents + 1

            local signalKind = API.ClassifyTauntActivity(activity)
            if not signalKind then return end

            API.ReceiveSignal(
                speaker,
                signalKind,
                "gesture",
                "wave",
                CurTime()
            )
        end

        local function OnEntityEmitSound(data)
            if not istable(data) then return end

            local signalKind = API.ParseGreetingSound(data.SoundName)
            if not signalKind then return end

            local speaker = ResolveSpeaker(data.Entity)
            if not IsValid(speaker) then return end

            API.Statistics.VoiceEvents = API.Statistics.VoiceEvents + 1

            API.ReceiveSignal(
                speaker,
                signalKind,
                "phrase",
                data.SoundName,
                CurTime()
            )
        end

        local function OnZManipGesture(speaker, animation)
            if not IsValid(speaker) or not speaker:IsPlayer() then return end

            API.Statistics.ZManipEvents = API.Statistics.ZManipEvents + 1

            local signalKind = API.ClassifyZManipAnimation(animation)
            if not signalKind then return end

            API.ReceiveSignal(
                speaker,
                signalKind,
                "gesture",
                animation,
                CurTime()
            )
        end

        hook.Add(
            "PlayerStartTaunt",
            "ZCAI.SandboxSocialSignals.PlayerStartTaunt",
            OnPlayerStartTaunt
        )

        hook.Add(
            "EntityEmitSound",
            "ZCAI.SandboxSocialSignals.EntityEmitSound",
            OnEntityEmitSound
        )

        hook.Add(
            "ZCAI_ZManipGesture",
            "ZCAI.SandboxSocialSignals.ZManipGesture",
            OnZManipGesture
        )

        API.ZManipObserverInstalled = false

        if istable(hg) and isfunction(hg.RunZManipAnim) then
            if not hg.ZCAI_SocialSignalObserverInstalled then
                local originalRunZManipAnim = hg.RunZManipAnim

                hg.RunZManipAnim = function(speaker, animation, revers, timeOverride, additionalTable)
                    -- Preserve the original Z-City dispatcher first. It sends
                    -- the animation to the relevant clients through PVS.
                    local result = originalRunZManipAnim(
                        speaker,
                        animation,
                        revers,
                        timeOverride,
                        additionalTable
                    )

                    -- This observer is deliberately narrow; only consumers
                    -- of the hook classify the small set of social tokens.
                    hook.Run(
                        "ZCAI_ZManipGesture",
                        speaker,
                        animation
                    )

                    return result
                end

                hg.ZCAI_SocialSignalObserverInstalled = true
            end

            API.ZManipObserverInstalled = true
        end

        local function FaceTarget(bot, target)
            if not IsValid(bot) or not IsValid(target) then return end

            local direction = target:WorldSpaceCenter() - bot:EyePos()
            if direction:LengthSqr() <= 1 then return end

            local current = bot:EyeAngles()
            bot:SetEyeAngles(Angle(current.p, direction:Angle().y, current.r))
        end

        local function IsStillVisible(bot, target, state)
            if not IsValid(target) or not target:IsPlayer() or not target:Alive() then
                return false
            end

            if bot:GetPos():Distance(target:GetPos()) >
                API.Settings.MaximumDistance then
                return false
            end

            return GetObservation(bot, target, state) ~= nil
        end

        local function RecordInteraction(bot, state, target, now, kind, result)
            local brain = state.sandboxCognition
            if not istable(brain) then return end

            brain.RecentInteractions = istable(brain.RecentInteractions) and
                brain.RecentInteractions or {}

            brain.RecentInteractions[target:EntIndex()] = {
                Entity = target,
                At = now,
                Type = "responded_to_" .. tostring(kind),
                GesturePlayed = result and result.GesturePlayed == true or false,
                PhrasePlayed = result and result.PhrasePlayed == true or false
            }

            if istable(brain.Needs) and isnumber(brain.Needs.Social) then
                brain.Needs.Social = math.max(0.2, brain.Needs.Social - 0.18)
            end
        end

        function API.UpdateBot(bot, state, now)
            if not IsValid(bot) or not istable(state) then return nil end

            local signals = API.EnsureState(bot, state)
            if not signals then return nil end

            now = tonumber(now) or CurTime()

            for speakerIndex, pending in pairs(signals.Pending) do
                local speaker = istable(pending) and pending.Entity or nil

                if not IsValid(speaker) or
                    not speaker:IsPlayer() or
                    pending.EntityIndex ~= speaker:EntIndex() then
                    signals.Pending[speakerIndex] = nil
                    continue
                end

                local expiresAt = tonumber(pending.ExpiresAt) or
                    ((pending.QueuedAt or now) + API.Settings.PendingLifetime)

                if now > expiresAt then
                    signals.Pending[speakerIndex] = nil
                    signals.Statistics.ResponsesExpired =
                        signals.Statistics.ResponsesExpired + 1
                    API.Statistics.ResponsesExpired =
                        API.Statistics.ResponsesExpired + 1
                    continue
                end

                if now < (pending.DueAt or now) then
                    continue
                end

                if not IsStillVisible(bot, speaker, state) then
                    signals.Pending[speakerIndex] = nil
                    signals.Statistics.ResponsesExpired =
                        signals.Statistics.ResponsesExpired + 1
                    API.Statistics.ResponsesExpired =
                        API.Statistics.ResponsesExpired + 1
                    continue
                end

                local disposition = Social.GetDisposition(bot, speaker)
                if disposition == "enemy" or disposition == "hostile" then
                    signals.Pending[speakerIndex] = nil
                    continue
                end

                local cooldownWait = API.GetCooldownWait(
                    pending.Kind,
                    bot.handGestureCD,
                    bot.phrCld,
                    now
                )

                if cooldownWait > 0 then
                    local nextDueAt = now + cooldownWait + 0.1

                    if nextDueAt > expiresAt then
                        signals.Pending[speakerIndex] = nil
                        signals.Statistics.ResponsesExpired =
                            signals.Statistics.ResponsesExpired + 1
                        signals.Statistics.CooldownTimeouts =
                            signals.Statistics.CooldownTimeouts + 1
                        API.Statistics.ResponsesExpired =
                            API.Statistics.ResponsesExpired + 1
                        API.Statistics.CooldownTimeouts =
                            API.Statistics.CooldownTimeouts + 1
                    else
                        pending.DueAt = nextDueAt
                        pending.CooldownDeferrals =
                            (pending.CooldownDeferrals or 0) + 1
                        signals.Statistics.CooldownDeferrals =
                            signals.Statistics.CooldownDeferrals + 1
                        API.Statistics.CooldownDeferrals =
                            API.Statistics.CooldownDeferrals + 1
                    end

                    continue
                end

                FaceTarget(bot, speaker)

                signals.Statistics.ResponsesAttempted =
                    signals.Statistics.ResponsesAttempted + 1
                API.Statistics.ResponsesAttempted =
                    API.Statistics.ResponsesAttempted + 1

                local result

                if pending.Kind == "greeting" then
                    result = Communication.Greet(bot)
                else
                    local gestureSuccess, gestureResult =
                        Communication.PerformGesture(bot, "thumb_up")

                    result = {
                        GesturePlayed = gestureSuccess == true,
                        GestureResult = gestureResult,
                        PhrasePlayed = false,
                        PhraseResult = "not_requested",
                        AnyPlayed = gestureSuccess == true
                    }
                end

                local successful = result and result.AnyPlayed == true

                signals.LastResponded[speakerIndex] = {
                    Entity = speaker,
                    At = now,
                    Kind = pending.Kind,
                    Channel = pending.Channel,
                    Successful = successful
                }

                signals.LastResponse = {
                    Entity = speaker,
                    Kind = pending.Kind,
                    Channel = pending.Channel,
                    At = now,
                    Successful = successful,
                    GesturePlayed = result and result.GesturePlayed == true or false,
                    GestureResult = result and tostring(result.GestureResult) or "unavailable",
                    PhrasePlayed = result and result.PhrasePlayed == true or false,
                    PhraseResult = result and tostring(result.PhraseResult) or "unavailable"
                }

                if successful then
                    signals.Statistics.ResponsesCompleted =
                        signals.Statistics.ResponsesCompleted + 1
                    API.Statistics.ResponsesCompleted =
                        API.Statistics.ResponsesCompleted + 1

                    if pending.Kind == "greeting" then
                        RecordInteraction(bot, state, speaker, now, pending.Kind, result)
                    end

                    Familiarity.RecordResponse(
                        bot,
                        state,
                        speaker,
                        {
                            Kind = "reply_to_" .. tostring(pending.Kind),
                            GesturePlayed = result and result.GesturePlayed == true or false,
                            PhrasePlayed = result and result.PhrasePlayed == true or false
                        },
                        now
                    )
                else
                    signals.Statistics.ResponsesFailed =
                        signals.Statistics.ResponsesFailed + 1
                    API.Statistics.ResponsesFailed =
                        API.Statistics.ResponsesFailed + 1
                end

                signals.Pending[speakerIndex] = nil

                -- One signal is handled per bot per Think callback to avoid
                -- multiple simultaneous voice/gesture actions.
                break
            end

            return signals
        end

        function API.GetStatus(bot, state)
            local signals = API.EnsureState(bot, state)
            if not signals then return nil end

            local pending = {}
            for _, item in pairs(signals.Pending) do
                if istable(item) and IsValid(item.Entity) then
                    pending[#pending + 1] = {
                        Target = item.Entity:Nick(),
                        Kind = item.Kind,
                        Channel = item.Channel,
                        DueAt = item.DueAt,
                        ExpiresAt = item.ExpiresAt,
                        CooldownDeferrals = item.CooldownDeferrals or 0
                    }
                end
            end

            return {
                Version = API.Version,
                Pending = pending,
                LastSignal = istable(signals.LastSignal) and {
                    Target = IsValid(signals.LastSignal.Entity) and
                        signals.LastSignal.Entity:Nick() or "invalid",
                    Kind = signals.LastSignal.Kind,
                    Channel = signals.LastSignal.Channel,
                    Detail = signals.LastSignal.Detail,
                    At = signals.LastSignal.At
                } or nil,
                LastResponse = istable(signals.LastResponse) and {
                    Target = IsValid(signals.LastResponse.Entity) and
                        signals.LastResponse.Entity:Nick() or "invalid",
                    Kind = signals.LastResponse.Kind,
                    Channel = signals.LastResponse.Channel,
                    At = signals.LastResponse.At,
                    Successful = signals.LastResponse.Successful,
                    GesturePlayed = signals.LastResponse.GesturePlayed,
                    GestureResult = signals.LastResponse.GestureResult,
                    PhrasePlayed = signals.LastResponse.PhrasePlayed,
                    PhraseResult = signals.LastResponse.PhraseResult
                } or nil,
                Statistics = table.Copy(signals.Statistics)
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

            local now = CurTime()
            local hiSignal = API.ParseGreetingSound("vo/npc/male01/hi01.wav")
            local ordinarySignal = API.ParseGreetingSound("vo/npc/female01/answer22.wav")
            local randomSignal = API.ParseGreetingSound("vo/trainyard/male01/cit_bench03.wav")
            local thumbSignal = API.ClassifyZManipAnimation("thump_up")

            Check(
                "Z-City wave activity is recognized as a greeting",
                API.ClassifyTauntActivity(ACT_GMOD_GESTURE_WAVE) == "greeting",
                tostring(ACT_GMOD_GESTURE_WAVE)
            )

            Check(
                "Z-City default hi voice assets are recognized",
                hiSignal == "greeting",
                tostring(hiSignal)
            )

            Check(
                "Ordinary voice lines are not misclassified as greetings",
                ordinarySignal == nil and randomSignal == nil,
                tostring(ordinarySignal) .. "/" .. tostring(randomSignal)
            )

            Check(
                "Native Z-Manip thumb-up is recognized",
                thumbSignal == "acknowledgement",
                tostring(thumbSignal)
            )

            Check(
                "Unrelated Z-Manip animations are ignored",
                API.ClassifyZManipAnimation("point") == nil and
                    API.ClassifyZManipAnimation("fuckyou") == nil,
                "Pointing and insulting gestures are not treated as greetings."
            )

            Check(
                "Repeated responses are protected by a cooldown",
                API.ShouldAcceptSignal(now, now - API.Settings.ResponseCooldown - 1) and
                    not API.ShouldAcceptSignal(now, now - 1),
                "Old signals accepted; recent signals suppressed."
            )

            Check(
                "Observation and direction limits are configured",
                API.Settings.MaximumDistance > 0 and
                    API.Settings.ObserverFacingDot > -1 and
                    API.Settings.SpeakerFacingDot > 0,
                tostring(API.Settings.MaximumDistance) .. " units"
            )

            local greetingWait = API.GetCooldownWait(
                "greeting",
                now + 2,
                now + 3,
                now
            )

            Check(
                "Greeting reply waits for both phrase and gesture cooldowns",
                greetingWait == 3,
                tostring(greetingWait)
            )

            local acknowledgementWait = API.GetCooldownWait(
                "acknowledgement",
                now + 2,
                now + 8,
                now
            )

            Check(
                "Thumb-up reply waits only for gesture cooldown",
                acknowledgementWait == 2,
                tostring(acknowledgementWait)
            )

            Check(
                "Cooldown deferral window exceeds the initial response delay",
                API.Settings.PendingLifetime > API.Settings.ResponseDelay + 2,
                tostring(API.Settings.PendingLifetime)
            )

            local firstState = IsValid(firstBot) and framework.GetBotState(firstBot) or nil
            local secondState = IsValid(secondBot) and framework.GetBotState(secondBot) or nil
            local firstSignals = istable(firstState) and
                API.EnsureState(firstBot, firstState) or nil
            local secondSignals = istable(secondState) and
                API.EnsureState(secondBot, secondState) or nil

            Check(
                "Per-bot social signal state exists",
                istable(firstSignals),
                IsValid(firstBot) and firstBot:Nick() or "No managed bot available."
            )

            Check(
                "Social signal state is isolated between bots",
                istable(firstSignals) and
                    istable(secondSignals) and
                    firstSignals ~= secondSignals and
                    firstSignals.Pending ~= secondSignals.Pending and
                    firstSignals.LastResponded ~= secondSignals.LastResponded,
                IsValid(secondBot) and secondBot:Nick() or "A second managed bot is required."
            )

            Check(
                "Native perception and communication dependencies are available",
                istable(framework.Perception) and
                    isfunction(Communication.Greet) and
                    isfunction(Communication.PerformGesture),
                "Visible-player records and native reply APIs are available."
            )

            Check(
                "Social-signal observers are installed",
                hook.GetTable().PlayerStartTaunt and
                    hook.GetTable().EntityEmitSound and
                    API.ZManipObserverInstalled,
                "PlayerStartTaunt, EntityEmitSound and Z-Manip dispatch observer."
            )

            return result
        end

        self.OnBotCreated = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotSpawn = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotThink = function(module, bot, state)
            if framework.ActiveModeID ~= "sandbox" then return end
            if not framework.CanBotAct(bot) then return end

            API.UpdateBot(bot, state, CurTime())
        end

        self.OnBotSpawn = function(module, bot, state)
            local signals = API.EnsureState(bot, state)
            if signals then
                -- A pending reply from before death must never fire after
                -- the bot returns to the world.
                signals.Pending = {}
            end
        end

        self.OnBotDeath = function(module, bot, state)
            local signals = API.EnsureState(bot, state)
            if signals then
                signals.Pending = {}
            end
        end

        self.OnBotRemoved = function(module, bot, state)
            if istable(state) then
                state.sandboxSocialSignals = nil
            end
        end

        concommand.Add("zcity_ai_sandbox_social_signals", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SANDBOX SOCIAL SIGNALS ==========")
            Log("Version: " .. API.Version)
            Log("Active mode: " .. tostring(framework.ActiveModeID))
            Log("Z-Manip observer installed: " .. tostring(API.ZManipObserverInstalled))

            for bot, state in pairs(framework.Bots) do
                if not IsValid(bot) then continue end

                local status = API.GetStatus(bot, state)
                if not status then continue end

                Log("--------------------------------------------")
                Log("Bot: " .. bot:Nick())
                Log("Pending signals: " .. #status.Pending)

                for _, pending in ipairs(status.Pending) do
                    Log("Pending: " .. tostring(pending.Kind) ..
                        " via " .. tostring(pending.Channel) ..
                        " from " .. tostring(pending.Target) ..
                        " | deferrals: " .. tostring(pending.CooldownDeferrals or 0))
                end

                if status.LastSignal then
                    Log("Last signal: " .. tostring(status.LastSignal.Kind) ..
                        " via " .. tostring(status.LastSignal.Channel) ..
                        " from " .. tostring(status.LastSignal.Target))
                end

                if status.LastResponse then
                    Log("Last response: " .. tostring(status.LastResponse.Successful) ..
                        " to " .. tostring(status.LastResponse.Target) ..
                        " (" .. tostring(status.LastResponse.Kind) .. ")")
                    Log("Gesture: " .. tostring(status.LastResponse.GesturePlayed) ..
                        " (" .. tostring(status.LastResponse.GestureResult) .. ")")
                    Log("Phrase: " .. tostring(status.LastResponse.PhrasePlayed) ..
                        " (" .. tostring(status.LastResponse.PhraseResult) .. ")")
                end

                Log("Received/merged/rejected: " ..
                    status.Statistics.SignalsReceived .. "/" ..
                    status.Statistics.SignalsMerged .. "/" ..
                    status.Statistics.SignalsRejected)
                Log("Responses attempted/completed/failed/expired: " ..
                    status.Statistics.ResponsesAttempted .. "/" ..
                    status.Statistics.ResponsesCompleted .. "/" ..
                    status.Statistics.ResponsesFailed .. "/" ..
                    status.Statistics.ResponsesExpired)
                Log("Cooldown deferrals/timeouts/suppressed signals: " ..
                    tostring(status.Statistics.CooldownDeferrals or 0) .. "/" ..
                    tostring(status.Statistics.CooldownTimeouts or 0) .. "/" ..
                    tostring(status.Statistics.CooldownSuppressedSignals or 0))
            end

            Log("Global events - wave/taunt: " .. API.Statistics.TauntEvents ..
                " | Z-Manip: " .. API.Statistics.ZManipEvents ..
                " | voice: " .. API.Statistics.VoiceEvents)
            Log("Signals - greetings: " .. API.Statistics.GreetingSignals ..
                " | acknowledgements: " .. API.Statistics.AcknowledgementSignals)
            Log("Responses attempted/completed/failed/expired: " ..
                API.Statistics.ResponsesAttempted .. "/" ..
                API.Statistics.ResponsesCompleted .. "/" ..
                API.Statistics.ResponsesFailed .. "/" ..
                API.Statistics.ResponsesExpired)
            Log("Global cooldown deferrals/timeouts/suppressed signals: " ..
                API.Statistics.CooldownDeferrals .. "/" ..
                API.Statistics.CooldownTimeouts .. "/" ..
                API.Statistics.CooldownSuppressedSignals)
            Log("Rejected - invisible: " .. API.Statistics.RejectedNotVisible ..
                " | direction: " .. API.Statistics.RejectedDirection ..
                " | cooldown: " .. API.Statistics.RejectedCooldown)
            Log("============================================")
        end)

        concommand.Add("zcity_ai_sandbox_social_signals_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            local result = API.RunSelfTest(bots[1], bots[2])

            Log("========== SANDBOX SOCIAL SIGNAL TEST ==========")

            for _, check in ipairs(result.Checks) do
                Log(
                    "[" .. (check.Passed and "PASS" or "FAIL") .. "] " ..
                    check.Name .. " - " .. check.Details
                )
            end

            Log("Checks: " .. #result.Checks ..
                " | passed: " .. result.Passed ..
                " | failed: " .. result.Failed)
            Log("=================================================")
        end)

        Log("Sandbox social signal perception v" .. API.Version .. " initialized.")
        Log("Human wave and hi-phrase recognition enabled.")
        Log("Human Z-Manip thumb-up recognition enabled.")
        Log("Replies require per-bot visibility, direction, neutral/friendly disposition and cooldown checks.")

        return true
    end
})
