local AIPlatoonRNG = import("/mods/rngai/lua/ai/statemachines/platoon-base-rng.lua").AIPlatoonRNG
local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local NavUtils = import("/lua/sim/navutils.lua")
local StateUtils = import('/mods/RNGAI/lua/AI/StateMachineUtilities.lua')
local RNGMAX = math.max
local GetUnitsAroundPoint = moho.aibrain_methods.GetUnitsAroundPoint
local GetThreatAtPosition = moho.aibrain_methods.GetThreatAtPosition
local mainWeaponPriorities = {
    categories.ANTIAIR,
    categories.GROUNDATTACK,
    categories.COMMAND,
    categories.EXPERIMENTAL,
    categories.TECH3 * categories.MOBILE,
    categories.STRUCTURE * categories.DEFENSE - categories.ANTIMISSILE,
    categories.TECH2 * categories.MOBILE,
    categories.TECH1 * categories.MOBILE,
    categories.ALLUNITS,
}

---@class AIPlatoonBehavior : AIPlatoon
---@field RetreatCount number 
---@field ThreatToEvade Vector | nil
---@field LocationToRaid Vector | nil
---@field OpportunityToRaid Vector | nil
AIPlatoonGunshipBehavior = Class(AIPlatoonRNG) {

    PlatoonName = 'GunshipBehavior',

    Start = State {

        StateName = 'Start',
        Debug = false,

        --- Initial state of any state machine
        ---@param self AIPlatoonGunshipBehavior
        Main = function(self)
            self:LogDebug(string.format('Welcome to the GunshipBehavior StateMachine'))
            local aiBrain = self:GetBrain()
            self.MergeType = 'AirGunshipMergeStateMachine'
            if self.PlatoonData.LocationType then
                self.LocationType = self.PlatoonData.LocationType
            else
                self.LocationType = 'MAIN'
            end
            if not self.MovementLayer then
                self.MovementLayer = self:GetNavigationalLayer()
            end
            self.EnemyRadius = 45
            self.Home = aiBrain.BuilderManagers[self.LocationType].Position
            self.CurrentPlatoonThreatAntiAir = self:CalculatePlatoonThreat('Air', categories.ALLUNITS)
            self.CurrentPlatoonThreatAntiSurface = self:CalculatePlatoonThreat('Surface', categories.ALLUNITS)
            StartGunshipThreads(aiBrain, self)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    DecideWhatToDo = State {

        StateName = 'DecideWhatToDo',

        --- The platoon searches for a target
        ---@param self AIPlatoonGunshipBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local target
            local platPos = self:GetPlatoonPosition()
            if not platPos then
                ----self:LogDebug(string.format('Gunship No Platpos, return'))
                return
            end
            local homeDist = VDist3Sq(platPos, self.Home)
            if aiBrain.BrainIntel.SuicideModeActive and aiBrain.BrainIntel.SuicideModeTarget and not aiBrain.BrainIntel.SuicideModeTarget.Dead then
                self.BuilderData = {
                    AttackTarget = aiBrain.BrainIntel.SuicideModeTarget,
                    Position = aiBrain.BrainIntel.SuicideModeTarget:GetPosition()
                }
                --LOG('gunship attacking target ')
                ----self:LogDebug(string.format('Gunship Attacking suicide target'))
                self:ChangeState(self.AttackTarget)
                return
            end
            --LOG('Gunship current enemy air threat '..tostring(self.CurrentEnemyAirThreat))
            --LOG('Gunship current platoon antiair threat '..tostring(self.CurrentPlatoonThreatAntiAir))
            if self.CurrentEnemyAirThreat > 0 and self.CurrentEnemyAirThreat > self.CurrentPlatoonThreatAntiAir and homeDist > 900 and not aiBrain.BrainIntel.SuicideModeActive then
                --LOG('Gunship Platoon has enemy threat around its current position')
                self:LogDebug(string.format('Gunship found air threat and is a certain distance from base'))
                local platoonHealth = 0
                for _, unit in self:GetPlatoonUnits() do
                    if not unit.Dead then
                        platoonHealth = platoonHealth + unit:GetHealth()
                    end
                end
                --LOG(string.format('GS Decision: Threat %s, PThreat %s, Dist %s, Health %s', self.CurrentEnemyAirThreat, self.CurrentPlatoonThreatAntiAir, homeDist, (platoonHealth or 'nil')))
                local enemyUnits = GetUnitsAroundPoint(aiBrain, (categories.MOBILE + categories.STRUCTURE) * categories.ANTIAIR, platPos, 75, 'Enemy')
                local totalEnemyAntiAirHealth = 0
                local totalEnemyAntiAirThreat = 0
                local newTarget
                for _, e in enemyUnits do
                    if e and not e.Dead then
                        if e.Layer ~= 'Sub' then
                            local bp = e.Blueprint
                            totalEnemyAntiAirThreat = totalEnemyAntiAirThreat + bp.Defense.AirThreatLevel
                            totalEnemyAntiAirHealth = totalEnemyAntiAirHealth + e:GetHealth()
                            if not newTarget and not bp.CategoriesHash.AIR then
                                newTarget = e
                            end
                        end
                    end
                end
                --LOG(string.format('Gunship Total platoon health decayed: '..tostring(platoonHealth / 45)))
                --LOG(string.format('Gunship Total enemy health multiplier: '..tostring(totalEnemyAntiAirHealth * 1.3)))
                --LOG(string.format('Gunship Total enemy threat: '..tostring(totalEnemyAntiAirThreat)))
                if totalEnemyAntiAirThreat < (self.CurrentPlatoonThreatAntiSurface * 0.65) and totalEnemyAntiAirHealth < platoonHealth then
                    --LOG('Gunship ignoring threat and attacking new target')
                    if newTarget then
                        self.BuilderData = {
                            AttackTarget = newTarget,
                            Position = table.copy(newTarget:GetPosition())
                        }
                        self:ChangeState(self.AttackTarget)
                        return
                    end
                else
                    --LOG('Gunship retreating')
                    self:ChangeState(self.Retreating)
                    return
                end
            end
            if self.BuilderData.RecheckPosition then
                local checkPos = self.BuilderData.RecheckPosition
                if StateUtils.SimpleTarget(self,aiBrain,checkPos) then
                    for i = table.getn(self.targetcandidates), 1, -1 do
                        local unit = self.targetcandidates[i]
                        if not unit or unit.Dead or not unit['rngdata'].machineworth or unit.Layer == 'Sub' then 
                            --RNGLOG('Unit with no machineworth is '..unit.UnitId) 
                            table.remove(self.targetcandidates,i) 
                        end
                    end
                    local closestTarget
                    for l, m in self.targetcandidates do
                        if m and not m.Dead then
                            local enemyPos = m:GetPosition()
                            local rx = platPos[1] - enemyPos[1]
                            local rz = platPos[3] - enemyPos[3]
                            local tmpDistance = rx * rx + rz * rz
                            tmpDistance = tmpDistance*m['rngdata'].machineworth
                            if not closestTarget or tmpDistance < closestTarget then
                                target = m
                                closestTarget = tmpDistance
                            end
                        end
                    end
                    if target then
                        self.targetcandidates = {}
                        self.BuilderData = {
                            AttackTarget = target,
                            Position = table.copy(target:GetPosition())
                        }
                        local targetPosition = self.BuilderData.Position
                        local tx = platPos[1] - targetPosition[1]
                        local tz = platPos[3] - targetPosition[3]
                        local targetDistance = tx * tx + tz * tz
                        if targetDistance < 22500 then
                            ----self:LogDebug(string.format('Gunship AttackTarget on high priority target'))
                            self:ChangeState(self.AttackTarget)
                            return
                        else
                            ----self:LogDebug(string.format('Gunship navigating to high priority experimental'))
                            self:ChangeState(self.Navigating)
                            return
                        end
                    end
                end
            end
            if not target then
                local target = RUtils.CheckHighPriorityTarget(aiBrain, nil, self, nil, nil, nil, false)
                if target then
                    self.BuilderData = {
                        AttackTarget = target,
                        Position = table.copy(target:GetPosition())
                    }
                    local targetPosition = self.BuilderData.Position
                    local tx = platPos[1] - targetPosition[1]
                    local tz = platPos[3] - targetPosition[3]
                    local targetDistance = tx * tx + tz * tz
                    if targetDistance < 22500 then
                        ----self:LogDebug(string.format('Gunship AttackTarget on high priority target'))
                        self:ChangeState(self.AttackTarget)
                        return
                    else
                        ----self:LogDebug(string.format('Gunship navigating to high priority experimental'))
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end
            if aiBrain.BasePerimeterMonitor[self.LocationType].AirUnits > 0 and aiBrain.BasePerimeterMonitor[self.LocationType].AntiAirThreat > self.CurrentPlatoonThreatAntiAir and homeDist > 900 then
                ----self:LogDebug(string.format('Gunship retreating due to perimeter monitor at '..tostring(self.LocationType)))
                self:ChangeState(self.Retreating)
                return
            end
            if self.BuilderData.AttackTarget and not self.BuilderData.AttackTarget.Tractored then 
                if not self.BuilderData.AttackTarget.Dead then
                    local targetPos = self.BuilderData.AttackTarget:GetPosition()
                    local newTarget
                    if VDist3Sq(platPos, targetPos) < 1225 then
                        local enemyUnits = GetUnitsAroundPoint(aiBrain, (categories.LAND + categories.STRUCTURE) * categories.ANTIAIR, targetPos, 35, 'Enemy')
                        for _, v in enemyUnits do
                            if v and not v.Dead then
                                if not newTarget and v.Layer ~= 'Sub' then
                                    newTarget = v
                                    break
                                end
                            end
                        end
                    end
                    if newTarget then
                        self.BuilderData = {
                            AttackTarget = newTarget,
                            Position = newTarget:GetPosition()
                        }
                    end
                    ----self:LogDebug(string.format('Gunship Attacking existing target'))
                    self:ChangeState(self.AttackTarget)
                    return
                else
                    self.BuilderData = {}
                end
            end
            if not target then
                local target = RUtils.CheckACUSnipe(aiBrain, 'Land')
                if target then
                    local targetPos = target:GetPosition()
                    local im = aiBrain.IntelManager
                    local gridX, gridZ = im:GetIntelGrid(targetPos)
                    local historicalThreat = im:GetHistoricalThreatInRings(gridX, gridZ, 'AntiAir', aiBrain.BrainIntel.IMAPConfig.Rings)
                    local threat = aiBrain:GetThreatAtPosition(targetPos, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiAir')
                    local maxThreat = math.max(historicalThreat, threat)
                    --LOG('Torpedo bomber high priority target found, historical antiair threat at grid position is '..tostring(maxThreat)..' current platoon threat is '..tostring(self.CurrentPlatoonThreatAntiNavy))
                    --self:LogDebug(string.format('Torpedo bomber historical threat at high priority position '..tostring(historicalThreat)))
                    if self.CurrentPlatoonThreatAntiSurface > math.min((maxThreat * 1.5), 90) then
                        self.BuilderData = {
                            AttackTarget = target,
                            Position = table.copy(target:GetPosition())
                        }
                        self:LogDebug(string.format('Gunship navigating to snipe ACU'))
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end
            if not target then
                local target = RUtils.CheckHighPriorityTarget(aiBrain, nil, self)
                if target then
                    self.BuilderData = {
                        AttackTarget = target,
                        Position = table.copy(target:GetPosition())
                    }

                    self:LogDebug(string.format('Gunship navigating to high priority target'))
                    self:ChangeState(self.Navigating)
                    return
                end
            end
            if not target then
                local currentThreat = self.CurrentPlatoonThreatAntiSurface or 0
                local maxThreat = math.max(currentThreat, 12)
                if not table.empty(aiBrain.prioritypoints) then
                    local point = RUtils.CheckPriorityTarget(aiBrain, false, self, 'AntiAir', 12, 'Allied', false, false, 'Sub')
                    if point then
                        if not self.retreat then
                            self.BuilderData = {
                                AttackTarget = point.unit,
                                Position = point.Position
                            }
                            self:LogDebug(string.format('Gunship navigating to priority point target'))
                            self:ChangeState(self.Navigating)
                            return
                        end
                    end
                end
            end
            if not target then
                local targetZone = aiBrain.IntelManager:GetBestZoneForPlatoon(self, 'airsurface')
                --LOG('Gunship platoon has selected a zone to check')
                --LOG('Zone Selected '..tostring(targetZone))
                
                if targetZone then
                    if targetZone == self.LastTargetZone then
                        local zonePosition = aiBrain.Zones.Land.zones[targetZone].pos
                        local rx = self.Pos[1] - zonePosition[1]
                        local rz = self.Pos[3] - zonePosition[3]
                        local currentZoneDistance = rx * rx + rz * rz
                        if currentZoneDistance < 1225 then
                            self:LogDebug(string.format('Zone detected was our starting base, go to loiter mode'))
                            self.BuilderData = {
                                TargetZone = targetZone,
                                Position = aiBrain.Zones.Land.zones[targetZone].pos,
                                CutOff = 400
                            }
                            self:LogDebug(string.format('Gunship navigating to zone target'))
                            self:ChangeState(self.ZoneLoiter)
                            return
                        end
                    end
                    self.BuilderData = {
                        TargetZone = targetZone,
                        Position = aiBrain.Zones.Land.zones[targetZone].pos,
                        CutOff = 400
                    }
                    --LOG('Gunship Zone Position '..tostring(repr(self.BuilderData.Position)))
                    self.LastTargetZone = targetZone
                    --self:LogDebug(string.format('DecideWhatToDo target zone navigate, zone selection '..targetZone))
                    self:LogDebug(string.format('Distance to zone is '..VDist3(self.Pos, self.dest)))
                    self:ChangeState(self.Navigating)
                    return
                end
            end
            if not target and VDist3Sq(platPos, self.Home) > 900 then
                self.BuilderData = {
                    Position = self.Home
                }
                ----self:LogDebug(string.format('Gunship has no target and is navigating back home'))
                self:ChangeState(self.Navigating)
                return
            elseif not target then
                for _, unit in self:GetPlatoonUnits() do
                    if not unit.Dead then
                        local health = unit:GetHealthPercent()
                        if not unit.Loading and health < 0.90 then
                            --LOG('Gunship needs refuel')
                            if not aiBrain.BrainIntel.AirStagingRequired and aiBrain:GetCurrentUnits(categories.AIRSTAGINGPLATFORM) < 1 then
                                aiBrain.BrainIntel.AirStagingRequired = true
                            elseif not aiBrain.BrainIntel.AirStagingRequired and not self.BuilderData.AttackTarget or self.BuilderData.AttackTarget.Dead then
                                --platoon:LogDebug(string.format('Gunship is low on fuel or health and is going to refuel'))
                                local plat = aiBrain:MakePlatoon('', '')
                                aiBrain:AssignUnitsToPlatoon(plat, {unit}, 'attack', 'None')
                                import("/mods/rngai/lua/ai/statemachines/platoon-air-refuel.lua").AssignToUnitsMachine({ StateMachine = 'Gunship', LocationType = self.LocationType}, plat, {unit})
                            end
                        end
                    end
                end
            end
            if not target and VDist3Sq(platPos, self.Home) < 900 then
                if self.PlatoonCount < 10 then
                    local plat = StateUtils.GetClosestPlatoonRNG(self, 'GunshipBehavior', false, 60)
                    if plat and plat.PlatoonCount and plat.PlatoonCount < 10 then
                        ----self:LogDebug(string.format('Gunship platoon is merging with another'))
                        local platUnits = plat:GetPlatoonUnits()
                        aiBrain:AssignUnitsToPlatoon(self, platUnits, 'Attack', 'None')
                        import("/mods/rngai/lua/ai/statemachines/platoon-air-gunship.lua").AssignToUnitsMachine({ }, plat, platUnits)
                    end
                end
            end
            coroutine.yield(25)
            ----self:LogDebug(string.format('Gunship has nothing to do'))
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Navigating = State {

        StateName = "Navigating",

        --- The platoon retreats from a threat
        ---@param self AIPlatoonGunshipBehavior
        Main = function(self)
            local platoonUnits = self:GetPlatoonUnits()
            local builderData = self.BuilderData
            local destination = builderData.Position
            local targetNavigation
            local attackTarget = self.BuilderData.AttackTarget
            if attackTarget then
                targetNavigation = true
            end
            local navigateDistanceCutOff = builderData.CutOff or 3600
            local destCutOff = math.sqrt(navigateDistanceCutOff) + 10
            if not destination then
                --LOG('no destination BuilderData '..repr(builderData))
                self:LogWarning(string.format('no destination to navigate to'))
                coroutine.yield(10)
                --LOG('No destiantion break out of Navigating')
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            local waypoint, length
            local endPoint = false
            IssueClearCommands(platoonUnits)

            local cache = { 0, 0, 0 }

            while not IsDestroyed(self) do
                local origin = self:GetPlatoonPosition()
                local platoonUnits = self:GetPlatoonUnits()
                waypoint, length = NavUtils.DirectionTo('Air', origin, destination, 80)
                if waypoint == destination then
                    local dx = origin[1] - destination[1]
                    local dz = origin[3] - destination[3]
                    endPoint = true
                    if dx * dx + dz * dz < navigateDistanceCutOff then
                        local movementPositions = StateUtils.GenerateGridPositions(destination, 6, self.PlatoonCount)
                        for k, unit in platoonUnits do
                            if not unit.Dead then 
                                if movementPositions[k] then
                                    --IssueMove({platoonUnits[k]}, movementPositions[k])
                                    StateUtils.IssueNavigationMove(unit, movementPositions[k], true)
                                else
                                    StateUtils.IssueNavigationMove(unit, destination, true)
                                end
                            end
                        end
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                end
                -- navigate towards waypoint 
                if not waypoint then
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                local movementPositions = StateUtils.GenerateGridPositions(waypoint, 5, self.PlatoonCount)
                for k, unit in platoonUnits do
                    if not unit.Dead then
                        if movementPositions[k] then
                            StateUtils.IssueNavigationMove(unit, movementPositions[k], true)
                        else
                            StateUtils.IssueNavigationMove(unit, waypoint, true)
                        end
                    end
                end
                -- check for opportunities
                local wx = waypoint[1]
                local wz = waypoint[3]
                local movementTimeout = 0
                local distanceTimeout
                while not IsDestroyed(self) do
                    WaitTicks(20)
                    if IsDestroyed(self) then
                        return
                    end
                    local position = self:GetPlatoonPosition()
                    -- check if we're near our current waypoint
                    local dx = position[1] - wx
                    local dz = position[3] - wz
                    local distance = dx * dx + dz * dz
                    if distance < navigateDistanceCutOff then
                        --LOG('close to waypoint position in second loop')
                        --LOG('distance is '..(dx * dx + dz * dz))
                        --LOG('CutOff is '..navigateDistanceCutOff)
                        if not endPoint then
                            IssueClearCommands(platoonUnits)
                        end
                        break
                    end
                    WaitTicks(10)
                    if not distanceTimeout or distanceTimeout == distance then
                        movementTimeout = movementTimeout + 1
                        if movementTimeout > 5 then
                            break
                        end
                    end
                    distanceTimeout = distance
                end
                if targetNavigation and attackTarget.Dead then
                    if self.BuilderData then
                        self.BuilderData.RecheckPosition = destination
                    end
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                if builderData.TargetZone then
                    --LOG('Arrived at zone, recheckposition')
                    if self.BuilderData then
                        self.BuilderData.RecheckPosition = destination
                    end
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                WaitTicks(1)
            end
        end,
    },

    Retreating = State {

        StateName = 'Retreating',

        --- The platoon raids the target
        ---@param self AIPlatoonGunshipBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local platoonUnits = self:GetPlatoonUnits()
            self.BuilderData = {
                Retreat = false
            }
            --LOG('Gunship platoon is trying to retreat, number of units in platoon is '..tostring(table.getn(platoonUnits)))
            IssueClearCommands(platoonUnits)
            IssueMove(platoonUnits, self.Home)
            coroutine.yield(2)
            self.BuilderData.Retreat = true
            --LOG('Issue move order for platoon units to home position of '..tostring(repr(self.Home))..' retreat is set as '..tostring(self.BuilderData.Retreat))
            local platPos = self:GetPlatoonPosition()
            --LOG('Ordered to retreat, current distance from base is '..tostring(VDist3Sq(platPos, self.Home)))
            while not IsDestroyed(self) and platPos and VDist3Sq(platPos, self.Home) > 2500 do
                --LOG('Waiting inside retreat loop, we should be moving home right now, distance to home is '..tostring(VDist3Sq(platPos, self.Home)))
                ----self:LogDebug(string.format('Gunship is in retreat mode, waiting until it arrives home, distance from home is '..VDist3Sq(platPos, self.Home)))
                coroutine.yield(25)
                platPos = self:GetPlatoonPosition()
            end
            if not platPos[1] then
                return
            end
            if VDist3Sq(platPos, self.Home) < 2500 then
                for _, unit in self:GetPlatoonUnits() do
                    if not unit.Dead then
                        local fuel = unit:GetFuelRatio()
                        local health = unit:GetHealthPercent()
                        if not unit.Loading and ((fuel > -1 and fuel < 0.5) or health < 0.8) then
                            --LOG('Gunship needs refuel')
                            if not aiBrain.BrainIntel.AirStagingRequired and aiBrain:GetCurrentUnits(categories.AIRSTAGINGPLATFORM) < 1 then
                                aiBrain.BrainIntel.AirStagingRequired = true
                            elseif not aiBrain.BrainIntel.AirStagingRequired and not self.BuilderData.AttackTarget or self.BuilderData.AttackTarget.Dead then
                                --platoon:LogDebug(string.format('Gunship is low on fuel or health and is going to refuel'))
                                local plat = aiBrain:MakePlatoon('', '')
                                aiBrain:AssignUnitsToPlatoon(plat, {unit}, 'attack', 'None')
                                import("/mods/rngai/lua/ai/statemachines/platoon-air-refuel.lua").AssignToUnitsMachine({ StateMachine = 'Gunship', LocationType = self.LocationType}, plat, {unit})
                            end
                        end
                    end
                end
            end
            if IsDestroyed(self) then
                return
            end
            if self.PlatoonCount < 10 then
                local plat = StateUtils.GetClosestPlatoonRNG(self, 'GunshipBehavior', false, 80)
                if plat and plat.PlatoonCount and plat.PlatoonCount < 10 then
                    local platUnits = plat:GetPlatoonUnits()
                    aiBrain:AssignUnitsToPlatoon(self, platUnits, 'Attack', 'None')
                    import("/mods/rngai/lua/ai/statemachines/platoon-air-gunship.lua").AssignToUnitsMachine({ }, plat, platUnits)
                end
            end
            self.CurrentEnemyAirThreat = 0
            self.BuilderData = {}
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    AttackTarget = State {

        StateName = 'AttackTarget',

        --- The platoon raids the target
        ---@param self AIPlatoonGunshipBehavior
        Main = function(self)
            local platoonUnits = self:GetPlatoonUnits()
            if self.BuilderData.AttackTarget and not self.BuilderData.AttackTarget.Dead and not self.BuilderData.AttackTarget.Tractored then
                local target = self.BuilderData.AttackTarget
                local targetPos = target:GetPosition()
                local movementPositions = StateUtils.GenerateGridPositions(targetPos, 6, self.PlatoonCount)
                for k, unit in platoonUnits do
                    if not unit.Dead and movementPositions[k] then
                        StateUtils.IssueNavigationMove(unit, movementPositions[k], true)
                    else
                        StateUtils.IssueNavigationMove(unit, targetPos, true)
                    end
                end
                coroutine.yield(35)
            else
                --LOG('No target to attack')
            end
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    ZoneLoiter = State {

        StateName = 'ZoneLoiter',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local builderData = self.BuilderData
            if not builderData.Position then
                WARN('No position passed to Gunsip platoon')
                self:ChangeState(self.DecideWhatToDo)
                return false
            end
            local counter = 0
            local target = RUtils.AIFindBrainTargetInRangeRNG(aiBrain, self.Pos, self, 'Attack', 120, {categories.MOBILE * categories.STRUCTURE - categories.INSIGNIFICANTUNIT - categories.WALL}, false)
            if target and not target.Dead then
                --LOG('Zone Control found target around loiter position')
                self.BuilderData = {
                    AttackTarget = target,
                    Position = target:GetPosition()
                }
                self:ChangeState(self.AttackTarget)
                return
            end
            local maxPlatoonRange = self['rngdata'].MaxPlatoonWeaponRange or 0
            local potentialTargetZone = StateUtils.SearchHighestThreatFromZone(aiBrain, self.Pos, 'land', 'antisurface')
            if potentialTargetZone and potentialTargetZone ~= self.ZoneID then
                local zonePos = potentialTargetZone.pos
                local rx = self.Pos[1] - zonePos[1]
                local rz = self.Pos[3] - zonePos[3]
                local distanceToZone = math.sqrt(rx * rx + rz * rz)
                local lerpPosition = RUtils.lerpy(self.Pos, zonePos, {distanceToZone, distanceToZone - math.max(15, maxPlatoonRange)})
                self.BuilderData = {
                    Position = lerpPosition,
                    CutOff = 225,
                    Loiter = true,
                }
                self:ChangeState(self.Navigating)
                return
            end
            local loiterLimit = Random(7, 15)
            while counter < loiterLimit and not IsDestroyed(self) do
                --LOG('Zone Control is loitering at rally pont')
                if aiBrain:GetNumUnitsAroundPoint(categories.MOBILE * categories.STRUCTURE - categories.INSIGNIFICANTUNIT - categories.WALL, self.Pos, 80, 'Enemy') > 0 then
                    self.BuilderData = {}
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                counter = counter + 1
                coroutine.yield(20)
            end
            self.BuilderData = {}
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

}

---@param data { Behavior: 'AIGunshipBehavior' }
---@param units Unit[]
AssignToUnitsMachine = function(data, platoon, units)
    if units and not table.empty(units) then
        -- meet platoon requirements
        import("/lua/sim/navutils.lua").Generate()
        import("/lua/sim/markerutilities.lua").GenerateExpansionMarkers()
        -- create the platoon
        setmetatable(platoon, AIPlatoonGunshipBehavior)
        platoon.PlatoonData = data.PlatoonData
        local platoonUnits = platoon:GetPlatoonUnits()
        local maxPlatoonDPS = 0
        if platoonUnits then
            for _, v in platoonUnits do
                if not platoon.machinedata then
                    platoon.machinedata = {name = 'GunShip',id=v.EntityId}
                end
                IssueClearCommands({v})
                v.PlatoonHandle = platoon
                for i = 1, v:GetWeaponCount() do
                    local wep = v:GetWeapon(i)
                    local weaponBlueprint = wep:GetBlueprint()
                    if weaponBlueprint.WeaponCategory == "Direct Fire" then
                        wep:SetWeaponPriorities(mainWeaponPriorities)
                    end
                end
            end
        end
        platoon:OnUnitsAddedToPlatoon()
        -- start the behavior
        ChangeState(platoon, platoon.Start)
        return
    end
end

---@param data { Behavior: 'AIBehaviorGunship' }
---@param units Unit[]
StartGunshipThreads = function(brain, platoon)
    brain:ForkThread(GunshipThreatThreads, platoon)
end

---@param aiBrain AIBrain
---@param platoon AIPlatoon
GunshipThreatThreads = function(aiBrain, platoon)
    coroutine.yield(2)
    while aiBrain:PlatoonExists(platoon) do
        platoon.Pos = platoon:GetPlatoonPosition()
        if not platoon.BuilderData.Retreat and not aiBrain.BrainIntel.SuicideModeActive then
            local enemyAntiAirThreat = aiBrain:GetThreatsAroundPosition(platoon.Pos, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiAir')
            --LOG('Gunship threat around position '..tostring(enemyAntiAirThreat))
            for _, v in enemyAntiAirThreat do
                if v[3] > 0 and VDist3Sq({v[1],0,v[2]}, platoon.Pos) < 10000 then
                    platoon.CurrentEnemyAirThreat = v[3]
                    --LOG('Threat has triggered decision state')
                    platoon:ChangeState(platoon.DecideWhatToDo)
                end
            end
        end
        if not aiBrain.BrainIntel.SuicideModeActive then
            local unitCount = 0
            local maxPlatoonDPS = 0
            for _, unit in platoon:GetPlatoonUnits() do
                if not unit.Dead then
                    local fuel = unit:GetFuelRatio()
                    local health = unit:GetHealthPercent()
                    --LOG(string.format('GS Thread: UnitHealth %s, Fuel %s, AirStagingReq %s', health, fuel, tostring(aiBrain.BrainIntel.AirStagingRequired)))
                    if not unit.Loading and ((fuel > -1 and fuel < 0.3) or health < 0.5) then
                        --LOG('Gunship needs refuel')
                        if not aiBrain.BrainIntel.AirStagingRequired and aiBrain:GetCurrentUnits(categories.AIRSTAGINGPLATFORM) < 1 then
                            aiBrain.BrainIntel.AirStagingRequired = true
                        elseif not aiBrain.BrainIntel.AirStagingRequired then
                            local needsRefuel
                            if platoon.BuilderData.AttackTarget and not platoon.BuilderData.AttackTarget.Dead then
                                local targetHPRatio = (platoon.BuilderData.AttackTarget and not platoon.BuilderData.AttackTarget.Dead) and platoon.BuilderData.AttackTarget:GetHealthPercent() or 1
                                local dynamicHealthLimit = 0.2 + (targetHPRatio * 0.3) -- Threshold scales from 0.2 (target dying) to 0.5 (target healthy)
                                needsRefuel = health < dynamicHealthLimit
                            end
                            if not platoon.BuilderData.AttackTarget or platoon.BuilderData.AttackTarget.Dead or needsRefuel or (fuel > -1 and fuel < 0.1) then 
                            --platoon:LogDebug(string.format('Gunship is low on fuel or health and is going to refuel'))
                                local plat = aiBrain:MakePlatoon('', '')
                                aiBrain:AssignUnitsToPlatoon(plat, {unit}, 'attack', 'None')
                                import("/mods/rngai/lua/ai/statemachines/platoon-air-refuel.lua").AssignToUnitsMachine({ StateMachine = 'Gunship', LocationType = platoon.LocationType}, plat, {unit})
                            end
                        end
                    end
                    if unit['rngdata'].ApproxDPS then
                        maxPlatoonDPS = maxPlatoonDPS + unit['rngdata'].ApproxDPS
                    end
                    unitCount = unitCount + 1
                end
            end
            platoon.PlatoonCount = unitCount
            platoon['rngdata'].MaxPlatoonDPS = maxPlatoonDPS
            platoon.CurrentPlatoonThreatAntiAir = platoon:CalculatePlatoonThreat('Air', categories.ALLUNITS)
            platoon.CurrentPlatoonThreatAntiSurface = platoon:CalculatePlatoonThreat('Surface', categories.ALLUNITS)
        end
        coroutine.yield(20)
    end
end