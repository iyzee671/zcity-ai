--[[
    ZCAI - Modular Bootstrapper
    Version: 1.1.0

    Responsibilities:
      - Initialize the ZCAI framework
      - Discover and load AI modules
      - Discover and load adapters
      - Discover and load behavior modes
      - Resolve dependencies
      - Initialize definitions in dependency order
      - Manage active adapters
      - Manage active behavior modes
      - Dispatch framework lifecycle events

    Loading order:
      1. Core
      2. Shared modules
      3. Adapter definitions
      4. Behavior mode definitions
      5. Initialize modules
      6. Initialize adapters
      7. Initialize behavior modes
      8. Start adapter detection

    Server-side only.
]]

if not SERVER then return end

--------------------------------------------------
-- FRAMEWORK INITIALIZATION
--------------------------------------------------

ZCAI = ZCAI or {}

ZCAI.Config = ZCAI.Config or {}

ZCAI.Bots = ZCAI.Bots or {}

local BOOT = {}

ZCAI.Bootstrap = BOOT

BOOT.Version = "1.1.0"

BOOT.Ready = false

BOOT.Loading = true

--------------------------------------------------
-- DIRECTORY CONFIGURATION
--------------------------------------------------

local ROOT_DIRECTORY = "autorun/zcity_ai"

local CORE_FILE =
    ROOT_DIRECTORY .. "/core.lua"

local MODULE_DIRECTORY =
    ROOT_DIRECTORY .. "/modules"

local ADAPTER_DIRECTORY =
    ROOT_DIRECTORY .. "/adapters"

local MODE_DIRECTORY =
    ROOT_DIRECTORY .. "/modes"

--------------------------------------------------
-- REGISTRIES
--------------------------------------------------

ZCAI.Modules = {}

ZCAI.ModuleOrder = {}

ZCAI.AdapterRegistry = {}

ZCAI.AdapterOrder = {}

ZCAI.ModeRegistry = {}

ZCAI.ActiveAdapterID = nil

ZCAI.ActiveAdapterContext = nil

ZCAI.ActiveModeID = nil

ZCAI.ActiveModeContext = nil

--------------------------------------------------
-- LOGGING
--------------------------------------------------

local function Log(message)

    print(
        "[ZCAI] [BOOTSTRAP] " ..
        tostring(message)
    )
end

--------------------------------------------------
-- IDENTIFIER NORMALIZATION
--------------------------------------------------

local function NormalizeIdentifier(identifier)

    if not isstring(identifier) then
        return nil
    end

    identifier = string.Trim(
        string.lower(identifier)
    )

    if identifier == "" then
        return nil
    end

    return identifier
end

--------------------------------------------------
-- PROTECTED CALLBACK EXECUTION
--------------------------------------------------

local function ProtectedCallback(
    owner,
    callbackName,
    ...
)
    if not istable(owner) then
        return false
    end

    local callback =
        owner[callbackName]

    if not isfunction(callback) then
        return true
    end

    local success, a, b, c = pcall(
        callback,
        owner,
        ...
    )

    if not success then

        Log(
            "Callback error [" ..
            tostring(owner.ID or "unknown") ..
            "." ..
            tostring(callbackName) ..
            "]: " ..
            tostring(a)
        )

        return false
    end

    return true, a, b, c
end

--------------------------------------------------
-- GENERIC REGISTRATION
--------------------------------------------------

local function RegisterDefinition(
    registry,
    identifier,
    definition,
    definitionType
)
    local id =
        NormalizeIdentifier(identifier)

    if not id then

        Log(
            "Rejected " ..
            definitionType ..
            " with invalid identifier."
        )

        return false
    end

    if not istable(definition) then

        Log(
            "Rejected " ..
            definitionType ..
            " '" ..
            id ..
            "': invalid definition."
        )

        return false
    end

    if registry[id] then

        Log(
            "Duplicate " ..
            definitionType ..
            " registration: " ..
            id
        )

        return false
    end

    definition.ID = id

    definition.Initialized = false

    definition.Failed = false

    registry[id] = definition

    Log(
        "Registered " ..
        definitionType ..
        ": " ..
        id
    )

    return true
end

--------------------------------------------------
-- MODULE REGISTRATION
--------------------------------------------------

function ZCAI.RegisterModule(identifier, definition)

    return RegisterDefinition(
        ZCAI.Modules,
        identifier,
        definition,
        "module"
    )
end

--------------------------------------------------
-- ADAPTER REGISTRATION
--------------------------------------------------

function ZCAI.RegisterAdapter(identifier, definition)

    return RegisterDefinition(
        ZCAI.AdapterRegistry,
        identifier,
        definition,
        "adapter"
    )
end

--------------------------------------------------
-- MODE REGISTRATION
--------------------------------------------------

function ZCAI.RegisterMode(identifier, definition)

    return RegisterDefinition(
        ZCAI.ModeRegistry,
        identifier,
        definition,
        "behavior mode"
    )
end

--------------------------------------------------
-- REGISTRY LOOKUPS
--------------------------------------------------

function ZCAI.GetModule(identifier)

    local id = NormalizeIdentifier(identifier)

    return id and ZCAI.Modules[id] or nil
end

function ZCAI.GetAdapter(identifier)

    local id = NormalizeIdentifier(identifier)

    return id and ZCAI.AdapterRegistry[id] or nil
end

function ZCAI.GetMode(identifier)

    local id = NormalizeIdentifier(identifier)

    return id and ZCAI.ModeRegistry[id] or nil
end

--------------------------------------------------
-- SORTED REGISTRY
--------------------------------------------------

local function GetSortedDefinitions(registry)

    local definitions = {}

    for _, definition in pairs(registry) do

        definitions[#definitions + 1] =
            definition
    end

    table.sort(definitions, function(a, b)

        local priorityA =
            tonumber(a.Priority) or 100

        local priorityB =
            tonumber(b.Priority) or 100

        if priorityA == priorityB then
            return a.ID < b.ID
        end

        return priorityA < priorityB
    end)

    return definitions
end

--------------------------------------------------
-- REGISTERED DEFINITION LISTS
--------------------------------------------------

function ZCAI.GetRegisteredModules()

    return GetSortedDefinitions(
        ZCAI.Modules
    )
end

function ZCAI.GetRegisteredAdapters()

    return GetSortedDefinitions(
        ZCAI.AdapterRegistry
    )
end

function ZCAI.GetRegisteredModes()

    return GetSortedDefinitions(
        ZCAI.ModeRegistry
    )
end

--------------------------------------------------
-- MODULE DEPENDENCY CHECK
--------------------------------------------------

local function AreModuleDependenciesReady(definition)

    if not istable(definition.Dependencies) then
        return true
    end

    for _, dependencyID in ipairs(definition.Dependencies) do

        local id =
            NormalizeIdentifier(dependencyID)

        if not id then
            return false
        end

        local dependency =
            ZCAI.Modules[id]

        if not dependency or
            dependency.Failed or
            not dependency.Initialized then

            return false
        end
    end

    return true
end

--------------------------------------------------
-- ADAPTER DEPENDENCY CHECK
--------------------------------------------------

local function AreAdapterDependenciesReady(definition)

    if not istable(definition.Dependencies) then
        return true
    end

    for _, dependencyID in ipairs(definition.Dependencies) do

        local id =
            NormalizeIdentifier(dependencyID)

        if not id then
            return false
        end

        local dependency =
            ZCAI.Modules[id]

        if not dependency or
            dependency.Failed or
            not dependency.Initialized then

            return false
        end
    end

    return true
end

--------------------------------------------------
-- INITIALIZE DEFINITIONS
--------------------------------------------------

local function InitializeDefinitions(
    registry,
    outputOrder,
    dependencyChecker,
    definitionType
)
    local pending =
        GetSortedDefinitions(registry)

    outputOrder = outputOrder or {}

    while #pending > 0 do

        local deferred = {}

        local madeProgress = false

        for _, definition in ipairs(pending) do

            if not dependencyChecker(definition) then

                deferred[#deferred + 1] =
                    definition

                continue
            end

            --------------------------------------------------
            -- INITIALIZE
            --------------------------------------------------

            local success, result =
                ProtectedCallback(
                    definition,
                    "Initialize",
                    ZCAI
                )

            if success and result ~= false then

                definition.Initialized = true

                definition.Failed = false

                outputOrder[#outputOrder + 1] =
                    definition

                Log(
                    "Initialized " ..
                    definitionType ..
                    ": " ..
                    definition.ID
                )

            else

                definition.Initialized = false

                definition.Failed = true

                Log(
                    definitionType ..
                    " initialization failed: " ..
                    definition.ID
                )
            end

            madeProgress = true
        end

        --------------------------------------------------
        -- UNRESOLVED DEPENDENCIES
        --------------------------------------------------

        if not madeProgress then

            for _, definition in ipairs(deferred) do

                definition.Failed = true

                Log(
                    "Could not initialize " ..
                    definitionType ..
                    " '" ..
                    definition.ID ..
                    "': missing, failed or cyclic dependency."
                )
            end

            break
        end

        pending = deferred
    end

    return outputOrder
end

--------------------------------------------------
-- INITIALIZE MODULES
--------------------------------------------------

local function InitializeModules()

    ZCAI.ModuleOrder = {}

    InitializeDefinitions(
        ZCAI.Modules,
        ZCAI.ModuleOrder,
        AreModuleDependenciesReady,
        "module"
    )
end

--------------------------------------------------
-- INITIALIZE ADAPTERS
--------------------------------------------------

local function InitializeAdapters()

    ZCAI.AdapterOrder = {}

    InitializeDefinitions(
        ZCAI.AdapterRegistry,
        ZCAI.AdapterOrder,
        AreAdapterDependenciesReady,
        "adapter"
    )
end

--------------------------------------------------
-- INITIALIZE MODES
--------------------------------------------------

local function InitializeModes()

    local modes =
        ZCAI.GetRegisteredModes()

    for _, mode in ipairs(modes) do

        local success, result =
            ProtectedCallback(
                mode,
                "Initialize",
                ZCAI
            )

        if success and result ~= false then

            mode.Initialized = true

            mode.Failed = false

            Log(
                "Initialized behavior mode: " ..
                mode.ID
            )

        else

            mode.Initialized = false

            mode.Failed = true

            Log(
                "Behavior mode initialization failed: " ..
                mode.ID
            )
        end
    end
end

--------------------------------------------------
-- ACTIVE ADAPTER LOOKUP
--------------------------------------------------

function ZCAI.GetActiveAdapter()

    if not ZCAI.ActiveAdapterID then
        return nil
    end

    return ZCAI.AdapterRegistry[
        ZCAI.ActiveAdapterID
    ]
end

--------------------------------------------------
-- ACTIVE ADAPTER SELECTION
--------------------------------------------------

function ZCAI.SetActiveAdapter(
    identifier,
    context
)
    local newID = nil

    if identifier ~= nil then

        newID =
            NormalizeIdentifier(identifier)

        if not newID then

            Log("Rejected invalid active adapter identifier.")

            return false
        end

        local newAdapter =
            ZCAI.AdapterRegistry[newID]

        if not newAdapter then

            Log(
                "Cannot activate unregistered adapter: " ..
                newID
            )

            return false
        end

        if not newAdapter.Initialized or
            newAdapter.Failed then

            Log(
                "Cannot activate uninitialized adapter: " ..
                newID
            )

            return false
        end
    end

    local previousID =
        ZCAI.ActiveAdapterID

    --------------------------------------------------
    -- SAME ADAPTER
    --------------------------------------------------

    if previousID == newID then

        ZCAI.ActiveAdapterContext =
            context

        return true
    end

    --------------------------------------------------
    -- DEACTIVATE PREVIOUS ADAPTER
    --------------------------------------------------

    local previousAdapter =
        previousID and
        ZCAI.AdapterRegistry[previousID] or
        nil

    if previousAdapter then

        ProtectedCallback(
            previousAdapter,
            "OnDeactivate",
            ZCAI.ActiveAdapterContext,
            newID
        )
    end

    --------------------------------------------------
    -- UPDATE ACTIVE ADAPTER
    --------------------------------------------------

    ZCAI.ActiveAdapterID = newID

    ZCAI.ActiveAdapterContext =
        context

    --------------------------------------------------
    -- ACTIVATE NEW ADAPTER
    --------------------------------------------------

    local newAdapter =
        newID and
        ZCAI.AdapterRegistry[newID] or
        nil

    if newAdapter then

        ProtectedCallback(
            newAdapter,
            "OnActivate",
            context,
            previousID
        )

        Log(
            "Active adapter: " ..
            newID
        )

    else

        Log("No active gamemode adapter.")
    end

    return true
end

--------------------------------------------------
-- ACTIVE ADAPTER REFRESH
--------------------------------------------------

function ZCAI.RefreshActiveAdapter()

    for _, adapter in ipairs(ZCAI.AdapterOrder) do

        if not adapter.Initialized or
            adapter.Failed then

            continue
        end

        --------------------------------------------------
        -- DETECTION
        --------------------------------------------------

        local success, canActivate, context =
            ProtectedCallback(
                adapter,
                "CanActivate",
                ZCAI
            )

        if not success or canActivate ~= true then
            continue
        end

        --------------------------------------------------
        -- OPTIONAL CONTEXT
        --------------------------------------------------

        if context == nil then

            local contextSuccess, adapterContext =
                ProtectedCallback(
                    adapter,
                    "GetAdapterContext",
                    ZCAI
                )

            if contextSuccess then
                context = adapterContext
            end
        end

        --------------------------------------------------
        -- SELECT ADAPTER
        --------------------------------------------------

        return ZCAI.SetActiveAdapter(
            adapter.ID,
            context
        )
    end

    --------------------------------------------------
    -- NO MATCH
    --------------------------------------------------

    ZCAI.SetActiveAdapter(
        nil,
        nil
    )

    return false
end

--------------------------------------------------
-- ACTIVE MODE LOOKUP
--------------------------------------------------

function ZCAI.GetActiveMode()

    if not ZCAI.ActiveModeID then
        return nil
    end

    return ZCAI.ModeRegistry[
        ZCAI.ActiveModeID
    ]
end

--------------------------------------------------
-- ACTIVE MODE SELECTION
--------------------------------------------------

function ZCAI.SetActiveMode(
    identifier,
    context
)
    local newID = nil

    if identifier ~= nil then

        newID =
            NormalizeIdentifier(identifier)

        if not newID then

            Log("Rejected invalid active mode identifier.")

            return false
        end

        local newMode =
            ZCAI.ModeRegistry[newID]

        if not newMode then

            Log(
                "Cannot activate unregistered mode: " ..
                newID
            )

            return false
        end

        if not newMode.Initialized or
            newMode.Failed then

            Log(
                "Cannot activate uninitialized mode: " ..
                newID
            )

            return false
        end
    end

    local previousID =
        ZCAI.ActiveModeID

    --------------------------------------------------
    -- SAME MODE
    --------------------------------------------------

    if previousID == newID then

        ZCAI.ActiveModeContext =
            context

        return true
    end

    --------------------------------------------------
    -- DEACTIVATE PREVIOUS MODE
    --------------------------------------------------

    local previousMode =
        previousID and
        ZCAI.ModeRegistry[previousID] or
        nil

    if previousMode then

        ProtectedCallback(
            previousMode,
            "OnDeactivate",
            context,
            newID
        )
    end

    --------------------------------------------------
    -- UPDATE ACTIVE MODE
    --------------------------------------------------

    ZCAI.ActiveModeID = newID

    ZCAI.ActiveModeContext =
        context

    --------------------------------------------------
    -- ACTIVATE NEW MODE
    --------------------------------------------------

    local newMode =
        newID and
        ZCAI.ModeRegistry[newID] or
        nil

    if newMode then

        ProtectedCallback(
            newMode,
            "OnActivate",
            context,
            previousID
        )

        Log(
            "Active behavior mode: " ..
            newID
        )

    else

        Log("No active behavior mode.")
    end

    return true
end

--------------------------------------------------
-- MODE EVENT DISPATCH
--------------------------------------------------

function ZCAI.DispatchModeEvent(
    eventName,
    ...
)
    if not isstring(eventName) then
        return false
    end

    local mode =
        ZCAI.GetActiveMode()

    if not mode or
        not mode.Initialized or
        mode.Failed then

        return false
    end

    return ProtectedCallback(
        mode,
        eventName,
        ZCAI.ActiveModeContext,
        ...
    )
end

--------------------------------------------------
-- ADAPTER EVENT DISPATCH
--------------------------------------------------

function ZCAI.DispatchAdapterEvent(
    eventName,
    ...
)
    if not isstring(eventName) then
        return false
    end

    local adapter =
        ZCAI.GetActiveAdapter()

    if not adapter or
        not adapter.Initialized or
        adapter.Failed then

        return false
    end

    return ProtectedCallback(
        adapter,
        eventName,
        ZCAI.ActiveAdapterContext,
        ...
    )
end

--------------------------------------------------
-- MODULE EVENT DISPATCH
--------------------------------------------------

function ZCAI.DispatchModuleEvent(
    eventName,
    bot,
    state,
    ...
)
    if not isstring(eventName) then
        return
    end

    --------------------------------------------------
    -- STANDARDIZE BOT STATE
    --------------------------------------------------

    if IsValid(bot) and
        istable(state) then

        if isfunction(ZCAI.EnsureBotState) then

            ZCAI.EnsureBotState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- GENERIC LIFECYCLE TRACKING
        --------------------------------------------------

        if isfunction(ZCAI.UpdateBotLifecycle) then

            ZCAI.UpdateBotLifecycle(
                bot,
                state,
                eventName
            )
        end
    end

    --------------------------------------------------
    -- MODULE EVENT PIPELINE
    --------------------------------------------------

    for _, module in ipairs(ZCAI.ModuleOrder) do

        if not module.Initialized or
            module.Failed then

            continue
        end

        ProtectedCallback(
            module,
            eventName,
            bot,
            state,
            ...
        )
    end
end

--------------------------------------------------
-- RECURSIVE LUA DIRECTORY LOADER
--------------------------------------------------

local function LoadLuaDirectory(
    directory,
    category
)
    local loadedCount = 0

    local files, directories = file.Find(
        directory .. "/*",
        "LUA",
        "nameasc"
    )

    files = files or {}

    directories = directories or {}

    --------------------------------------------------
    -- LOAD LUA FILES
    --------------------------------------------------

    for _, fileName in ipairs(files) do

        if string.lower(fileName:sub(-4)) ~= ".lua" then
            continue
        end

        local path =
            directory .. "/" .. fileName

        local success, err = pcall(
            include,
            path
        )

        if success then

            loadedCount = loadedCount + 1

            Log(
                "Loaded " ..
                category ..
                ": " ..
                path
            )

        else

            Log(
                "Failed to load " ..
                path ..
                ": " ..
                tostring(err)
            )
        end
    end

    --------------------------------------------------
    -- RECURSIVE SUBDIRECTORIES
    --------------------------------------------------

    for _, subdirectory in ipairs(directories) do

        loadedCount = loadedCount +
            LoadLuaDirectory(
                directory .. "/" .. subdirectory,
                category
            )
    end

    return loadedCount
end

--------------------------------------------------
-- LOAD CORE
--------------------------------------------------

Log(
    "Starting modular bootstrapper v" ..
    BOOT.Version
)

local coreSuccess, coreError =
    pcall(
        include,
        CORE_FILE
    )

if not coreSuccess then

    Log("FATAL: Failed to load the ZCAI core.")

    Log(tostring(coreError))

    BOOT.Loading = false

    return
end

Log(
    "Core loaded. Version: " ..
    tostring(ZCAI.Version or "unknown")
)

--------------------------------------------------
-- LOAD SHARED MODULES
--------------------------------------------------

local moduleFiles =
    LoadLuaDirectory(
        MODULE_DIRECTORY,
        "module"
    )

--------------------------------------------------
-- LOAD ADAPTER DEFINITIONS
--------------------------------------------------

local adapterFiles =
    LoadLuaDirectory(
        ADAPTER_DIRECTORY,
        "adapter"
    )

--------------------------------------------------
-- LOAD BEHAVIOR MODES
--------------------------------------------------

local modeFiles =
    LoadLuaDirectory(
        MODE_DIRECTORY,
        "behavior mode"
    )

--------------------------------------------------
-- INITIALIZE MODULES
--------------------------------------------------

InitializeModules()

--------------------------------------------------
-- INITIALIZE ADAPTERS
--------------------------------------------------

InitializeAdapters()

--------------------------------------------------
-- INITIALIZE MODES
--------------------------------------------------

InitializeModes()

--------------------------------------------------
-- COUNT INITIALIZED DEFINITIONS
--------------------------------------------------

local initializedAdapters = 0

for _, adapter in pairs(
    ZCAI.AdapterRegistry
) do

    if adapter.Initialized then
        initializedAdapters = initializedAdapters + 1
    end
end

local initializedModes = 0

for _, mode in pairs(
    ZCAI.ModeRegistry
) do

    if mode.Initialized then
        initializedModes = initializedModes + 1
    end
end

--------------------------------------------------
-- COMPLETE BOOTSTRAP
--------------------------------------------------

BOOT.Loading = false

BOOT.Ready = true

--------------------------------------------------
-- ADAPTER DETECTION TIMER
--------------------------------------------------

timer.Remove("ZCAI.AdapterDetection")

local adapterInterval =
    tonumber(ZCAI.Config.AdapterDetectionInterval) or 1

timer.Create(
    "ZCAI.AdapterDetection",
    math.max(adapterInterval, 0.25),
    0,
    function()

        if not ZCAI or
            not ZCAI.Bootstrap or
            not ZCAI.Bootstrap.Ready then

            return
        end

        ZCAI.RefreshActiveAdapter()
    end
)

-- Initial detection.
ZCAI.RefreshActiveAdapter()

--------------------------------------------------
-- INITIALIZATION SUMMARY
--------------------------------------------------

Log("----------------------------------------")

Log("Modular framework initialized.")

Log(
    "Core version: " ..
    tostring(ZCAI.Version)
)

Log(
    "Module files loaded: " ..
    moduleFiles
)

Log(
    "Initialized modules: " ..
    #ZCAI.ModuleOrder
)

Log(
    "Adapter files loaded: " ..
    adapterFiles
)

Log(
    "Registered adapters: " ..
    table.Count(ZCAI.AdapterRegistry)
)

Log(
    "Initialized adapters: " ..
    initializedAdapters
)

Log(
    "Behavior mode files loaded: " ..
    modeFiles
)

Log(
    "Registered behavior modes: " ..
    table.Count(ZCAI.ModeRegistry)
)

Log(
    "Initialized behavior modes: " ..
    initializedModes
)

Log(
    "Active adapter: " ..
    tostring(ZCAI.ActiveAdapterID)
)

Log(
    "Active behavior mode: " ..
    tostring(ZCAI.ActiveModeID)
)

Log("Use zcity_ai_spawn to create a bot.")

Log("----------------------------------------")