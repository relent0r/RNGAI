local AIPlatoonRNG = import("/mods/rngai/lua/ai/statemachines/platoon-base-rng.lua").AIPlatoonRNG
local AIAttackUtils = import('/lua/AI/aiattackutilities.lua')
local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local NavUtils = import('/lua/sim/NavUtils.lua')
local IntelManagerRNG = import('/mods/RNGAI/lua/IntelManagement/IntelManager.lua')
local StateUtils = import('/mods/RNGAI/lua/AI/StateMachineUtilities.lua')
local MAP = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetMap()

local Random = Random
local IsDestroyed = IsDestroyed

local RNGGETN = table.getn
local RNGTableEmpty = table.empty
local RNGINSERT = table.insert
local RNGSORT = table.sort
local RNGMAX = math.max

local PlatoonExists = moho.aibrain_methods.PlatoonExists
local GetNumUnitsAroundPoint = moho.aibrain_methods.GetNumUnitsAroundPoint

---@class AIPlatoonNavalZoneControlBehavior : AIPlatoon
AIPlatoonNavalZoneControlBehavior = Class(AIPlatoonRNG) {

    PlatoonName = 'NavalZoneControlBehavior',
    Debug = false,

    Start = State {

        StateName = 'Start',

        --- Initial state of any state machine
        ---@param self AIPlatoonNavalZoneControlBehavior
        Main = function(self)

            self:LogDebug(string.format('Welcome to the NavalZoneControlBehavior StateMachine'))

            -- requires navigational mesh
            if not NavUtils.IsGenerated() then
                self:LogWarning('requires generated navigational mesh')
                self:ChangeState(self.Error)
                return
            end
            if not self.MovementLayer then
                self.MovementLayer = self:GetNavigationalLayer()
            end
            local aiBrain = self:GetBrain()
            self.MergeType = 'NavalMergeStateMachine'
            self.ZoneType = self.PlatoonData.ZoneType or 'control'
            if aiBrain.EnemyIntel.NavalPhase > 2 then
                self.EnemyRadius = 75
                self.EnemyRadiusSq = 75 * 75
            else
                self.EnemyRadius = 60
                self.EnemyRadiusSq = 60 * 60
            end
            if self.PlatoonData.LocationType then
                self.LocationType = self.PlatoonData.LocationType
            else
                self.LocationType = 'MAIN'
            end
            self.MassRaidTable = {}
            self.Home = aiBrain.BuilderManagers[self.LocationType].Position
            self.ScoutSupported = true
            self.ScoutUnit = false
            self.atkPri = {}
            self.PlatoonLimit = self.PlatoonData.PlatoonLimit or 18
            self.ZoneType = self.PlatoonData.ZoneType or 'control'
            self.CurrentPlatoonThreatDirectFireAntiSurface = self:CalculatePlatoonThreat('Surface', categories.DIRECTFIRE)
            self.CurrentPlatoonThreatIndirectFireAntiSurface = self:CalculatePlatoonThreat('Surface', categories.INDIRECTFIRE)
            self.CurrentPlatoonThreatAntiSurface = self.CurrentPlatoonThreatDirectFireAntiSurface + self.CurrentPlatoonThreatIndirectFireAntiSurface
            self.CurrentPlatoonThreatAntiNavy = self:CalculatePlatoonThreat('Sub', categories.ALLUNITS)
            self.CurrentPlatoonThreatAntiAir = self:CalculatePlatoonThreat('Air', categories.ALLUNITS)
            StartZoneControlThreads(aiBrain, self)
            self:ChangeState(self.DecideWhatToDo)
            return

        end,
    },

    DecideWhatToDo = State {

        StateName = 'DecideWhatToDo',

        --- The platoon searches for a target
        ---@param self AIPlatoonNavalZoneControlBehavior
        Main = function(self)
            if IsDestroyed(self) then
                return
            end
            --self:LogDebug(string.format('DecideWhatToDo for Naval Zone Control'))
            local aiBrain = self:GetBrain()
            local threat
            local unsafeTargetFound = false
            local navalZones = aiBrain.Zones and aiBrain.Zones.Naval
            local currentZoneId = navalZones and navalZones.index and MAP:GetZoneID(self.Pos, navalZones.index)
            local currentZone = navalZones and navalZones.zones and currentZoneId and navalZones.zones[currentZoneId]
            if navalZones and navalZones.zones and not currentZone and self.ZoneID then
                currentZone = navalZones.zones[self.ZoneID]
            end
            local currentBuilderManager = currentZone and currentZone.BuilderManager
            local currentFactoryManager = currentBuilderManager and currentBuilderManager.FactoryManager
            local currentActiveNavalBase = currentFactoryManager and currentFactoryManager.LocationActive
            local currentStatus = aiBrain.GridPresence:GetInferredStatus(self.Pos)
            if self.CurrentPlatoonThreatAntiSurface > 0 then
                threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, true, true, false)
            else
                threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, false, true, false)
            end
            --LOG('Naval zone control decide what to do, max platoon weapon rnge is '..tostring(self['rngdata'].MaxPlatoonWeaponRange))
            if threat.allySub and threat.enemySub and threat.enemyrange > 0 
            and (threat.allySub*1.1 < threat.enemySub and threat.enemyrange >= self['rngdata'].MaxPlatoonWeaponRange or threat.allySub*1.3 < threat.enemySub) and currentStatus ~= 'Allied'
            or threat.allySub and threat.enemySub and threat.allySurface and threat.enemySurface and threat.enemyrange > 0 and (threat.allySurface*1.1 < threat.enemySurface 
            and threat.allySub*1.1 < threat.enemySub and threat.enemyrange >= self['rngdata'].MaxPlatoonWeaponRange or threat.allySub*1.3 < threat.enemySub and threat.allySurface*1.1 < threat.enemySurface) and currentStatus ~= 'Allied' then
                --self:LogDebug(string.format('Retreating due to threat'))
                --self:LogDebug(string.format('Enemy Threat '..threat.enemyTotal..' max enemy weapon range '..threat.enemyrange))
                --self:LogDebug(string.format('Ally Threat '..threat.allyTotal..' max ally weapon range '..threat.allyrange))
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos, true)
                local basePos
                if not closestBase then
                    basePos = aiBrain.BuilderManagers['MAIN'].Position
                else
                    basePos = aiBrain.BuilderManagers[closestBase].Position
                end
                local bx = self.Pos[1] - basePos[1]
                local bz = self.Pos[3] - basePos[3]
                local baseDistance = bx * bx + bz * bz
                if baseDistance > 900 and not currentActiveNavalBase then
                    self:ChangeState(self.Retreating)
                    return
                end
            end
            local target
            if not target then
                --self:LogDebug(string.format('Checking for simple target'))
                if StateUtils.SimpleNavalTarget(self, aiBrain) then
                    local primaryTarget = self.targetcandidates[1]
                    local bufferPosition
                    local targetSafe = true
                    if currentZone and not currentZone.BuilderManager.FactoryManager.LocationActive then
                        bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(self, aiBrain, primaryTarget)
                    end
                    if not targetSafe then
                        coroutine.yield(2)
                        if IsDestroyed(self) then
                            return
                        end
                    end
                    if targetSafe then
                        self:ChangeState(self.CombatLoop)
                        return
                    end
                    if bufferPosition and NavUtils.CanPathTo(self.MovementLayer, self.Pos, bufferPosition) then
                        local distX = self.Pos[1] - bufferPosition[1]
                        local distZ = self.Pos[3] - bufferPosition[3]
                        if distX * distX + distZ * distZ > 400 then
                            self.BuilderData = {
                                Position = bufferPosition,
                                CutOff = 225
                            }
                            self.dest = bufferPosition
                            local path = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, bufferPosition, 1000, 160)
                            if path and RNGGETN(path) > 0 then
                                self.path = path
                                self:ChangeState(self.Navigating)
                                return
                            end
                        else
                            CenterAndMergeNearbyPlatoonsRNG(self, self.MergeType, 65, 25, false)
                            coroutine.yield(30)
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                end
            end
            local bestZoneId, bestPos = IntelManagerRNG.GetIntelManager(aiBrain):GetBestNavalZoneForPlatoon(self, self.ZoneType, self.ZoneID, false)
            if bestZoneId and bestPos then
                --LOG('Naval Best Zone Returns '..tostring(bestZoneId)..' at '..tostring(bestPos[1])..':'..tostring(bestPos[3]))
                local posY = bestPos[2] or GetSurfaceHeight(bestPos[1], bestPos[3])
                local attackPosition = { bestPos[1], posY, bestPos[3] }
                local bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(self, aiBrain, false, attackPosition, 225)
                if not targetSafe then
                    --LOG('Naval Zone Target is not safe, retreating')
                    coroutine.yield(2)
                    if IsDestroyed(self) then
                        return
                    end

                    local hasActiveFactory = currentZone
                        and currentZone.BuilderManager
                        and currentZone.BuilderManager.FactoryManager
                        and currentZone.BuilderManager.FactoryManager.LocationActive

                    if not hasActiveFactory then
                        if bufferPosition and NavUtils.CanPathTo(self.MovementLayer, self.Pos, bufferPosition) then
                            local distSq = VDist2Sq(self.Pos[1], self.Pos[3], bufferPosition[1], bufferPosition[3])
                            if distSq > 400 then
                                self.BuilderData = {
                                    Position = bufferPosition,
                                    CutOff = 225,
                                }
                                self.dest = bufferPosition
                                local path = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, bufferPosition, 1000, 160)
                                if path and RNGGETN(path) > 0 then
                                    self.path = path
                                    self:ChangeState(self.Navigating)
                                    return
                                end
                            else
                                --LOG('Naval We are trying to merge with other platooons')
                                CenterAndMergeNearbyPlatoonsRNG(self, self.MergeType, 65, 25, false)
                                coroutine.yield(30)
                                self:ChangeState(self.DecideWhatToDo)
                                return
                            end
                        end
                    end
                elseif NavUtils.CanPathTo(self.MovementLayer, self.Pos, attackPosition) then
                    --LOG('Naval control target safe, start navigation    ')
                    local posDistanceSq = VDist2Sq(self.Pos[1], self.Pos[3], attackPosition[1], attackPosition[3])
                    if posDistanceSq > 6400 then
                        self.BuilderData = {
                            Position = attackPosition,
                            CutOff = 400,
                        }
                        self.dest = self.BuilderData.Position
                        local path, reason = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, attackPosition, 1000, 160)
                        if path and RNGGETN(path) > 0 then
                            self.path = path
                            self:LogDebug(string.format('Navigating to naval zone %s at %s:%s', tostring(bestZoneId), tostring(attackPosition[1]), tostring(attackPosition[3])))
                            self:ChangeState(self.Navigating)
                            return
                        end
                    else
                        if StateUtils.SimpleNavalTarget(self, aiBrain) then
                            self:LogDebug('DecideWhatToDo found simple naval target')
                            self:ChangeState(self.CombatLoop)
                            return
                        end
                    end
                end
            end
            if not target then
                local targetCandidates, targetApproachPositions
                local searchFilter = (categories.NAVAL + categories.AMPHIBIOUS + categories.HOVER + categories.STRUCTURE) - categories.INSIGNIFICANTUNIT
                self:LogDebug(string.format('Looking for target via IMAP'))
                targetCandidates, targetApproachPositions = StateUtils.GetClosestTargetByIMAP(aiBrain, self, self.Home, 'Naval', searchFilter, 'AntiSub', 'Water')
                if not targetCandidates then
                    coroutine.yield(2)
                    if IsDestroyed(self) then
                        return
                    end
                end
                if targetCandidates then
                    self:LogDebug(string.format('targetCandidates return, looking for closest target'))
                    local closestTarget
                    local closestTargetPos
                    local closestAttackPosition
                    for l, m in targetCandidates do
                        if m and not m.Dead then
                            --self:LogDebug(string.format('targetCandidate '..m.UnitId))
                            local enemyPos = m:GetPosition()
                            local rx = self.Home[1] - enemyPos[1]
                            local rz = self.Home[3] - enemyPos[3]
                            local tmpDistance = rx * rx + rz * rz
                            if m.Blueprint.CategoriesHash.STRUCTURE then
                                tmpDistance = tmpDistance
                            else
                                local unitValue = m['rngdata'].machineworth or 1
                                tmpDistance = tmpDistance*unitValue
                            end
                            if not closestTarget or tmpDistance < closestTarget then
                                target = m
                                closestTargetPos = enemyPos
                                closestAttackPosition = (targetApproachPositions and targetApproachPositions[m.EntityId]) or enemyPos
                                closestTarget = tmpDistance
                            end
                        end
                    end
                    if target and closestTargetPos and closestAttackPosition and NavUtils.CanPathTo(self.MovementLayer, self.Pos, closestAttackPosition) then
                        local bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(self, aiBrain, target, closestTargetPos, 400)
                        if not targetSafe then
                            coroutine.yield(2)
                            if IsDestroyed(self) then
                                return
                            end
                        end
                        if not targetSafe then
                            if currentZone and not currentZone.BuilderManager.FactoryManager.LocationActive and bufferPosition and NavUtils.CanPathTo(self.MovementLayer, self.Pos, bufferPosition) then
                                local distX = self.Pos[1] - bufferPosition[1]
                                local distZ = self.Pos[3] - bufferPosition[3]
                                if distX * distX + distZ * distZ > 400 then
                                    self.BuilderData = {
                                        Position = bufferPosition,
                                        CutOff = 225
                                    }
                                    self.dest = bufferPosition
                                    local path = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, bufferPosition, 1000, 160)
                                    if path and RNGGETN(path) > 0 then
                                        self.path = path
                                        self:ChangeState(self.Navigating)
                                        return
                                    end
                                else
                                    CenterAndMergeNearbyPlatoonsRNG(self, self.MergeType, 65, 25, false)
                                    coroutine.yield(30)
                                    self:ChangeState(self.DecideWhatToDo)
                                    return
                                end
                            end
                        else
                            local rx = self.Pos[1] - closestAttackPosition[1]
                            local rz = self.Pos[3] - closestAttackPosition[3]
                            local posDistance = rx * rx + rz * rz
                            if posDistance > 6400 then
                                self:LogDebug(string.format('Moving to target'))
                                self.BuilderData = {
                                    AttackTarget = target,
                                    Position = closestAttackPosition,
                                    CutOff = 400
                                }
                                self.dest = self.BuilderData.Position
                                local path, reason = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, self.BuilderData.Position, 1000, 160)
                                if path and RNGGETN(path) > 0 then
                                    self.path = path
                                    self:ChangeState(self.Navigating)
                                    return
                                else
                                    self:LogDebug(string.format('No path or no entries in path returned'..tostring(self.Pos)))
                                end
                            else
                                --self:LogDebug(string.format('target is close, combat loop'))
                                --LOG('GetClosestTargetByIMAP found, position is closer than 6400')
                                self.targetcandidates = {target}
                                self:ChangeState(self.CombatLoop)
                                return
                            end
                        end
                    else
                        self:LogDebug(string.format('Have attack position but cant path to it, position is '..tostring(closestAttackPosition and closestAttackPosition[1])..':'..tostring(closestAttackPosition and closestAttackPosition[3])))
                    end
                else
                    self:LogDebug(string.format('No targetCandidate table'))
                end
            end
            if not target and self.CurrentPlatoonThreatDirectFireAntiSurface > 0 then
                --LOG('Platoon is looking for frigate raid markers')
                local frigateRaidMarkers = aiBrain.EnemyIntel.FrigateRaidMarkers
                --LOG('Frigate raid maker table size is '..tostring(table.getn(frigateRaidMarkers)))
                local gameTime = GetGameTimeSeconds()
                for _, v in frigateRaidMarkers do
                    local firingDistance = VDist3Sq(v.Position, v.RaidPosition)
                    --LOG('Firing Distance '..tostring(firingDistance)..' Max direct fire range '..tostring(self['rngdata'].MaxDirectFireRange))
                    if math.sqrt(firingDistance) <= self['rngdata'].MaxDirectFireRange and NavUtils.CanPathTo(self.MovementLayer, self.Pos, v.RaidPosition) then
                        if v.LastRaidTime + 30 > gameTime then
                            --LOG('Position already raided recently')
                            self:LogDebug(string.format('Position has already been raided recently'))
                            coroutine.yield(1)
                            continue
                        else
                            local surfaceThreat = aiBrain:GetThreatAtPosition(v.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiSurface')
                            if surfaceThreat > 0 then
                                local threat=RUtils.GrabPosDangerRNG(aiBrain,v.Position,self.EnemyRadius,self.EnemyRadius, true, true, false, true)
                                if threat.enemyTotal and threat.enemyrange > 0 and threat.enemyTotal*1.1 > self.CurrentPlatoonThreatAntiSurface and threat.enemyrange > self['rngdata'].MaxPlatoonWeaponRange or threat.enemySub > 0 and self.CurrentPlatoonThreatAntiNavy < threat.enemySub*1.2 then
                                    --LOG('Positon is too scary for naval platoon')
                                    coroutine.yield(1)
                                    continue
                                end
                            end
                            v.LastRaidTime = gameTime
                        end
                        --LOG('Trying to raid position')
                        local rx = self.Pos[1] - v.RaidPosition[1]
                        local rz = self.Pos[3] - v.RaidPosition[3]
                        local posDistance = rx * rx + rz * rz
                        if posDistance > 400 then
                            --LOG('Distance is greater than 400 units, navigating')
                            self:LogDebug(string.format('Moving to target'))
                            self.BuilderData = {
                                Position = v.RaidPosition,
                                CutOff = 400
                            }
                            self.dest = self.BuilderData.Position
                            local path, reason = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, 'Water', self.Pos, self.BuilderData.Position, 1000, 160)
                            if path and RNGGETN(path) > 0 then
                                self.path = path
                                self:ChangeState(self.Navigating)
                                return
                            else
                                self:LogDebug(string.format('No path or no entries in path returned'..tostring(self.Pos)))
                            end
                        else
                            --self:LogDebug(string.format('target is close, combat loop'))
                            --LOG('Distance is less than 400 units, navigating')
                            self:MoveToLocation(v.RaidPosition, false)
                            coroutine.yield(50)
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                end
            end
            --LOG('Naval Platoon found no target positions so they are retreating, our max platoon range was '..tostring(self['rngdata'].MaxPlatoonWeaponRange))
            local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos, true)
            local basePos
            if not closestBase then
                basePos = aiBrain.BuilderManagers['MAIN'].Position
            else
                if aiBrain.BuilderManagers[closestBase].FactoryManager.RallyPoint then
                    basePos = aiBrain.BuilderManagers[closestBase].FactoryManager.RallyPoint
                else
                    basePos = aiBrain.BuilderManagers[closestBase].Position
                end
            end
            if basePos and not unsafeTargetFound and not currentActiveNavalBase then
                self:LogDebug(string.format('No positions or targets found, retreating back to base'))
                coroutine.yield(25)
                self:ChangeState(self.Retreating)
                return
            end
            self:LogDebug(string.format(
                'DecideWhatToDo found no safe target%s; reevaluating in place',
                unsafeTargetFound and ' and will not retreat for target threat' or ''
            ))
            local idleDestination = StateUtils.GetIdleNavalDestinationRNG(self)
            if idleDestination then
                local platoonPosition = self:GetPlatoonPosition()
                if platoonPosition then
                    local dx = platoonPosition[1] - idleDestination.Position[1]
                    local dz = platoonPosition[3] - idleDestination.Position[3]
                    local path
                    if dx * dx + dz * dz <= 100 then
                        path = { idleDestination.Position }
                    else
                        path = AIAttackUtils.PlatoonGenerateSafePathToRNG(
                            aiBrain, 'Water', self.Pos, idleDestination.Position, 1000, 160
                        )
                    end
                    if path and RNGGETN(path) > 0 then
                        self.path = path
                        self.BuilderData = idleDestination
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end
            coroutine.yield(25)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,

    },

    Navigating = State {

        StateName = "Navigating",
        StateColor = 'ffffff',

        --- The platoon retreats from a threat
        ---@param self AIPlatoonNavalZoneControlBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            if not self.BuilderData.Position then
                self:LogWarning('Naval attack platoon has no path to position')
                WARN('RNGAI DEBUG: Naval attack platoon has no path to position')
                coroutine.yield(25)
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            --self:LogDebug(string.format('Navigating platoon'))
            local searchRange
            if self['rngdata'].MaxDirectFireRange then
                searchRange = math.max(self['rngdata'].MaxDirectFireRange, self.EnemyRadius)
            else
                searchRange = self.EnemyRadius
            end
            local attackPosition = self.BuilderData.Position
            self.dest = attackPosition
            local path = self.path
            local idleFallback = self.BuilderData.IdleFallback
            local reinforcePlatoon = self.BuilderData.ReinforcePlatoon
            if idleFallback then
                if reinforcePlatoon then
                    if not PlatoonExists(aiBrain, reinforcePlatoon) then
                        self.BuilderData = {}
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                    attackPosition = reinforcePlatoon:GetPlatoonPosition()
                end
                local platoonPosition = self:GetPlatoonPosition()
                if not attackPosition or not platoonPosition then
                    self.BuilderData = {}
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                local dx = platoonPosition[1] - attackPosition[1]
                local dz = platoonPosition[3] - attackPosition[3]
                if dx * dx + dz * dz <= 100 then
                    if reinforcePlatoon then
                        StateUtils.MergeIntoTargetPlatoonRNG(self, reinforcePlatoon)
                    end
                    self.BuilderData = {}
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
            end
            if not path then
                ----self:LogDebug(string.format('No path for naval platoon '..reason))
                ----self:LogDebug(string.format('BuilderData '..repr(self.BuilderData)))
                ----self:LogDebug(string.format('Current Pos '..repr(self.Pos)))
            end
            local bAggroMove = self.PlatoonData.AggressiveMove or false
            local platUnits = self:GetPlatoonUnits()
            local categoryList = self.PlatoonData.PrioritizedCategories or { categories.NAVAL }
            IssueClearCommands(platUnits)
            --RNGLOG('* NavalAttackAIRNG Path to attack position found')
            local pathNodesCount = RNGGETN(path)
            if pathNodesCount == 0 then
                self:LogDebug(string.format('Number of nodes in path is zero, we are going to retreat for now'))
                coroutine.yield(25)
                self:ChangeState(self.Retreating)
                return
            end
            
            for i=1, pathNodesCount do
                --self:LogDebug(string.format('Moving to destination. i: '..i..' coords '..repr(path[i])))
                --self:LogDebug(string.format('Current platoon pos is '..repr(self.Pos)))
                if bAggroMove then
                    self:AggressiveMoveToLocation(path[i])
                elseif i ~= pathNodesCount then
                    self:MoveToLocation(path[i], false)
                elseif i == pathNodesCount then
                    self:AggressiveMoveToLocation(path[i])
                end
                --RNGLOG('* AI-RNG: * HuntAIPATH:: moving to Waypoint')
                local Lastdist
                local Stuck = 0
                local attackFormation = false
                while PlatoonExists(aiBrain, self) do
                    coroutine.yield(1)
                    if reinforcePlatoon then
                        if not PlatoonExists(aiBrain, reinforcePlatoon) then
                            self.BuilderData = {}
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                        attackPosition = reinforcePlatoon:GetPlatoonPosition()
                        if not attackPosition then
                            self.BuilderData = {}
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                    local targetPosition
                    local enemyUnitCount = GetNumUnitsAroundPoint(aiBrain, (categories.ANTINAVY + categories.NAVAL + categories.AMPHIBIOUS) - categories.SCOUT - categories.ENGINEER, self.Pos, searchRange, 'Enemy')
                    if enemyUnitCount > 0 then
                        --self:LogDebug(string.format('Naval platoon found enemy unit'))
                        local target, acuInRange, acuUnit, totalThreat = RUtils.AIFindBrainTargetInCloseRangeRNG(aiBrain, self, self.Pos, 'Attack', searchRange, (categories.MOBILE * (categories.NAVAL + categories.AMPHIBIOUS) + categories.STRUCTURE * categories.ANTINAVY) - categories.AIR - categories.SCOUT - categories.WALL, categoryList, false)
                        IssueClearCommands(self:GetSquadUnits('Attack'))
                        --self:LogDebug(string.format('Enemy found while pathing'))
                        --self:LogDebug(string.format('Our antisurface threat '..repr(self.CurrentPlatoonThreatAntiSurface)))
                        --self:LogDebug(string.format('enemy antisurface threat '..repr(totalThreat['AntiSurface'])))
                        --self:LogDebug(string.format('Our antinavy threat '..repr(self.CurrentPlatoonThreatAntiNavy)))
                        --self:LogDebug(string.format('enemy threat '..repr(totalThreat['AntiNaval'])))
                        local hasEnemyAnchor = (target and not target.Dead) or acuUnit
                        local surfaceOutmatched = (self.CurrentPlatoonThreatAntiSurface or 0) < (totalThreat['AntiSurface'] or 0)
                        local navyOutmatched = (self.CurrentPlatoonThreatAntiNavy or 0) < (totalThreat['AntiNaval'] or 0)

                        if hasEnemyAnchor and (surfaceOutmatched and navyOutmatched) then
                            --self:LogDebug(string.format('High threat taking action'))
                            if target and not target.Dead then
                                targetPosition = target:GetPosition()
                            elseif acuUnit then
                                targetPosition = acuUnit:GetPosition()
                            end
                            self:SetPlatoonFormationOverride('NoFormation')
                            self:Stop()
                            self:MoveToLocation(RUtils.AvoidLocation(targetPosition, self.Pos,80), false)
                            coroutine.yield(60)
                            --RNGLOG('Naval AI : Find platoon to merge with')
                            if IsDestroyed(self) then
                                return
                            end
                            local mergePlatoon, alternatePos = StateUtils.GetClosestPlatoonRNG(self,'NavalZoneControlBehavior', false ,122500)
                            if alternatePos then
                                --self:LogDebug(string.format('Centering Platoon Units'))
                                local waitTime = RUtils.CenterPlatoonUnitsRNG(self, self.Pos)
                                --self:LogDebug(string.format('Centering Platoon Units, wait time is '..waitTime))
                                waitTime = waitTime * 10
                                coroutine.yield(waitTime)
                            else
                                --RNGLOG('No Naval alternatePos found')
                            end
                            if alternatePos then
                                local Lastdist
                                local dist
                                local Stuck = 0
                                --self:LogDebug(string.format('Attempting to merge with another platoon'))
                                while PlatoonExists(aiBrain, self) do
                                    coroutine.yield(10)
                                    if IsDestroyed(self) then
                                        return
                                    end
                                    if mergePlatoon and PlatoonExists(aiBrain, mergePlatoon) then
                                        --RNGLOG('MergeWith Platoon position updated')
                                        alternatePos = mergePlatoon:GetPlatoonPosition()
                                    end
                                    local platUnits = self:GetPlatoonUnits()
                                    IssueClearCommands(platUnits)
                                    self:MoveToLocation(alternatePos, false)
                                    local px = alternatePos[1] - self.Pos[1]
                                    local pz = alternatePos[3] - self.Pos[3]
                                    local dist = px * px + pz * pz
                                    if dist < 225 then
                                        self:Stop()
                                        if mergePlatoon and PlatoonExists(aiBrain, mergePlatoon) then
                                            local merged = StateUtils.MergeWithNearbyPlatoonsRNG(self, 'NavalMergeStateMachine', 65, 25, false)
                                            if not merged then
                                                --self:LogDebug(string.format('We didnt merge for some reason'))
                                            end
                                        end
                                    --RNGLOG('Arrived at either friendly Naval Attack')
                                        break
                                    end
                                    if Lastdist ~= dist then
                                        Stuck = 0
                                        Lastdist = dist
                                    else
                                        Stuck = Stuck + 1
                                        if Stuck > 15 then
                                            self:Stop()
                                            break
                                        end
                                    end
                                    coroutine.yield(30)
                                    --RNGLOG('End of movement loop we are '..VDist3(PlatoonPosition, alternatePos)..' from alternate position')
                                end
                            end
                        end
                        if target and not target.Dead then
                            self.BuilderData = {
                                AttackTarget = target,
                                Position = target:GetPosition(),
                                CutOff = 400
                            }
                            self:LogDebug(string.format('Target found, moving to combat loop'))
                            self.targetcandidates = {target}
                            self:ChangeState(self.CombatLoop)
                            return
                        else
                            self:MoveToLocation(path[i], false)
                            break
                        end
                    end
                    local ex = path[pathNodesCount][1] - self.Pos[1]
                    local ez = path[pathNodesCount][3] - self.Pos[3]
                    local distEnd = ex * ex + ez * ez
                    if not attackFormation and distEnd < 6400 and enemyUnitCount == 0 then
                        attackFormation = true
                        --self:LogDebug(string.format('Close to destination switching to attack formation'))
                        self:SetPlatoonFormationOverride('AttackFormation')
                    end
                    local nx = path[i][1] - self.Pos[1]
                    local nz = path[i][3] - self.Pos[3]
                    local dist = nx * nx + nz * nz
                    if dist < 625 then
                        --self:LogDebug(string.format('Breaking to move to next path node'))
                        local platUnits = self:GetPlatoonUnits()
                        IssueClearCommands(platUnits)
                        break
                    end
                    if Lastdist ~= dist then
                        Stuck = 0
                        Lastdist = dist
                    -- No, we are not moving, wait 100 ticks then break and use the next weaypoint
                    else
                        Stuck = Stuck + 1
                        if Stuck > 15 then
                            self:LogDebug(string.format('Platoon is considered stuck, stopping and deciding what to do'))
                            self:Stop()
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                    --RNGLOG('* AI-RNG: * HuntAIPATH: End of movement loop, wait 20 ticks at :'..GetGameTimeSeconds())
                    coroutine.yield(20)
                    if not attackPosition then
                        --LOG('No attack position passed to naval zone control')
                    end
                    if not self.Pos then
                        --LOG('Not self pos in naval zone control')
                    end
                    local ax = attackPosition[1] - self.Pos[1]
                    local az = attackPosition[3] - self.Pos[3]
                    local attackPositionDistance = ax * ax + az * az
                    if idleFallback then
                        if attackPositionDistance <= 100 then
                            if reinforcePlatoon and PlatoonExists(aiBrain, reinforcePlatoon) then
                                StateUtils.MergeIntoTargetPlatoonRNG(self, reinforcePlatoon)
                            end
                            self.BuilderData = {}
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    elseif attackPositionDistance < (self['rngdata'].MaxPlatoonWeaponRange * self['rngdata'].MaxPlatoonWeaponRange) then
                        --self:LogDebug(string.format('Attack Position in weapons range, deciding what to do'))
                        self.BuilderData = {}
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                end
                if IsDestroyed(self) then
                    return
                end
            end
            --self:LogDebug(string.format('Navigation loop finished, deciding what to do, should we actually be here?'))
            coroutine.yield(15)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,

    },

    Retreating = State {

        StateName = 'Retreating',

        --- The platoon searches for a target
        ---@param self AIPlatoonNavalZoneControlBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local LocationType = self.PlatoonData.LocationType or 'MAIN'
            local platoonLimit = self.PlatoonData.PlatoonLimit or 25
            local mainBasePos
            local baseRetreat = false
            local mergeDistance = 122500
            if LocationType then
                mainBasePos = aiBrain.BuilderManagers[LocationType].Position
            else
                mainBasePos = aiBrain.BuilderManagers['MAIN'].Position
            end
            ----self:LogDebug(string.format('Naval attack platoon ordered to retreat, main base pos is '..repr(mainBasePos)))
            self:SetPlatoonFormationOverride('NoFormation')
            self:Stop()
            self:MoveToLocation(mainBasePos, false)
            --RNGLOG('Naval Retreat move back towards main base')
            coroutine.yield(60)
            --RNGLOG('Naval AI : Find platoon to merge with')
            if IsDestroyed(self) then
                return
            end
            local mergePlatoon, alternatePos = StateUtils.GetClosestPlatoonRNG(self,'NavalZoneControlBehavior', false, mergeDistance)
            local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos, true)
            if alternatePos and closestBase then
                --self:LogDebug(string.format('Found mergePlatoon, checking if base is closer'))
                local basePos = aiBrain.BuilderManagers[closestBase].Position
                local bx = basePos[1] - self.Pos[1]
                local bz = basePos[3] - self.Pos[3]
                local baseDist = bx * bx + bz * bz
                local px = alternatePos[1] - self.Pos[1]
                local pz = alternatePos[3] - self.Pos[3]
                local platDist = px * px + pz * pz
                if baseDist > 900 and baseDist < platDist and NavUtils.CanPathTo(self.MovementLayer, self.Pos, basePos) then
                    --self:LogDebug(string.format('base is closer, retreat to that'))
                    baseRetreat = true
                    alternatePos = basePos
                elseif baseDist < 900 then
                    --self:LogDebug(string.format('base is too close, just try and merge with another platoon'))
                    mergeDistance = 3600
                end
            end
            if alternatePos then
                --self:LogDebug(string.format('Naval attack retreat centering'))
                local waitTime = RUtils.CenterPlatoonUnitsRNG(self, self.Pos)
                --self:LogDebug(string.format('Centering Platoon Units, wait time is '..waitTime))
                waitTime = waitTime * 10
                coroutine.yield(waitTime)
            elseif closestBase then
                --self:LogDebug(string.format('No mergePlatoon found but closest base identified'))
                local basePos = aiBrain.BuilderManagers[closestBase].Position
                baseRetreat = true
                alternatePos = basePos
            end
            if alternatePos then
                --self:LogDebug(string.format('Moving to alternate pos'))
                local Lastdist
                local Stuck = 0
                while PlatoonExists(aiBrain, self) do
                    --RNGLOG('Moving to alternate position')
                    --RNGLOG('We are '..VDist3(PlatoonPosition, alternatePos)..' from alternate position')
                    coroutine.yield(10)
                    if baseRetreat then
                        if IsDestroyed(self) then
                            return
                        end
                        local tempPlatoon, tempPos = StateUtils.GetClosestPlatoonRNG(self,'NavalZoneControlBehavior', false, mergeDistance)
                        if tempPlatoon and tempPos then
                            local px = tempPos[1] - self.Pos[1]
                            local pz = tempPos[3] - self.Pos[3]
                            local tempDist = px * px + pz * pz
                            local bx = alternatePos[1] - self.Pos[1]
                            local bz = alternatePos[3] - self.Pos[3]
                            local baseDist = bx * bx + bz * bz
                            if tempDist < baseDist then
                                baseRetreat = false
                                mergePlatoon = tempPlatoon
                                alternatePos = tempPos
                            end
                        end
                    end
                    if not baseRetreat and mergePlatoon and PlatoonExists(aiBrain, mergePlatoon) then
                        --self:LogDebug(string.format('Getting merge platoons current location'))
                        alternatePos = mergePlatoon:GetPlatoonPosition()
                    end
                    local platUnits = self:GetPlatoonUnits()
                    IssueClearCommands(platUnits)
                    self:MoveToLocation(alternatePos, false)
                    local px = alternatePos[1] - self.Pos[1]
                    local pz = alternatePos[3] - self.Pos[3]
                    local dist = px * px + pz * pz
                    if dist < 225 then
                        self:Stop()
                        if mergePlatoon and PlatoonExists(aiBrain, mergePlatoon) then
                            StateUtils.MergeWithNearbyPlatoonsRNG(self, 'NavalZoneControlBehavior', 65, 25, true)
                        end
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                    if Lastdist ~= dist then
                        Stuck = 0
                        Lastdist = dist
                    else
                        Stuck = Stuck + 1
                        if Stuck > 15 then
                            --self:LogDebug(string.format('Platoon considered stuck, exit'))
                            self:Stop()
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                    
                    if baseRetreat then
                        local threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, true, true, false)
                        if threat.allyTotal and threat.enemyTotal and threat.enemyrange > 0 and (threat.allyTotal > threat.enemyTotal*1.1 and threat.enemyrange <= self['rngdata'].MaxPlatoonWeaponRange or threat.allySub > threat.enemySub*1.2) then
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    end
                    coroutine.yield(30)
                    --RNGLOG('End of movement loop we are '..VDist3(PlatoonPosition, alternatePos)..' from alternate position')
                end
            end
            --self:LogDebug(string.format('DecideWhatToDo nohing to do, loop again'))
            coroutine.yield(15)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,

    },

    CombatLoop = State {

        StateName = 'CombatLoop',
    
        --- The platoon searches for a target
        ---@param self AIPlatoonNavalCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local units = self:GetPlatoonUnits()
    
            if not aiBrain.BrainIntel.SuicideModeActive then
                for i = table.getn(self.targetcandidates), 1, -1 do
                    local unit = self.targetcandidates[i]
                    if unit and not unit.Dead and not unit['rngdata'].machineworth then
                        if not unit['rngdata'] then
                            unit['rngdata'] = {}
                        end
                        local unitData = unit['rngdata']
                        local unithealth = StateUtils.GetTrueHealth(unit, true)
                        unitData.machinevalue = unit.Blueprint.Economy.BuildCostMass/unithealth
                        unitData.machineworth = unitData.machinevalue/unithealth
                    end
                    if not unit or unit.Dead then 
                        --RNGLOG('Unit with no machineworth is '..unit.UnitId) 
                        table.remove(self.targetcandidates, i) 
                    end
                end
            end
    
            local target
            local maxEnemyDirectIndirectRange
            local maxEnemyDirectIndirectRangeDistance
            local approxThreat
            local lofCheckCount = 0
            local terrainBlockDetected = false
            local lofCache = {}
    
            for _, unit in units do
                if unit and not unit.Dead then
                    local unitPos = unit:GetPosition()
                    local unitRange = unit['rngdata'].MaxWeaponRange or 0
                    local unitRangeSq = unitRange * unitRange
                    local unitRole = unit['rngdata'].Role
                    local target
                    local closestTargetDistSq
                    local closestTargetScore
                    local closestRoleTargetScore
                    local maxEnemyDirectIndirectRangeSq
                    local maxEnemyDirectIndirectDistSq

                    if aiBrain.BrainIntel.SuicideModeActive and aiBrain.BrainIntel.SuicideModeTarget and not aiBrain.BrainIntel.SuicideModeTarget.Dead then
                        target = aiBrain.BrainIntel.SuicideModeTarget
                        local targetPos = target:GetPosition()
                        local dx = unitPos[1] - targetPos[1]
                        local dz = unitPos[3] - targetPos[3]
                        closestTargetDistSq = dx * dx + dz * dz
                    else
                        for _, candidate in self.targetcandidates do
                            if candidate and not candidate.Dead then
                                local enemyPos = candidate:GetPosition()
                                local dx = unitPos[1] - enemyPos[1]
                                local dz = unitPos[3] - enemyPos[3]
                                local rawDistSq = dx * dx + dz * dz
                                local candidateRange = candidate['rngdata'].MaxWeaponRange or 0
                                local candidateRangeSq = candidateRange * candidateRange
                                local immediateThreat = candidateRangeSq > 0 and rawDistSq < candidateRangeSq

                                if immediateThreat then
                                    if not maxEnemyDirectIndirectRangeSq or candidateRangeSq > maxEnemyDirectIndirectRangeSq then
                                        maxEnemyDirectIndirectRangeSq = candidateRangeSq
                                        maxEnemyDirectIndirectDistSq = rawDistSq
                                    elseif candidateRangeSq == maxEnemyDirectIndirectRangeSq and (not maxEnemyDirectIndirectDistSq or rawDistSq < maxEnemyDirectIndirectDistSq) then
                                        maxEnemyDirectIndirectDistSq = rawDistSq
                                    end
                                end

                                local score = rawDistSq
                                if unitRole ~= 'MissileShip' and unitRole ~= 'Cruiser' then
                                    local machineWorth = candidate['rngdata'].machineworth or 1
                                    local denomSq = unitRangeSq > 0 and unitRangeSq or 1
                                    score = (rawDistSq / denomSq) * machineWorth
                                end

                                if unitRole == 'MissileShip' then
                                    local beyondDirectFire = (not maxEnemyDirectIndirectDistSq) or (rawDistSq > maxEnemyDirectIndirectDistSq)
                                    if candidate['rngdata'].TargetType and beyondDirectFire then
                                        if not closestRoleTargetScore or score < closestRoleTargetScore then
                                            target = candidate
                                            closestTargetDistSq = rawDistSq
                                            closestRoleTargetScore = score
                                        end
                                    elseif (not closestRoleTargetScore and (not closestTargetScore or score < closestTargetScore)) or immediateThreat then
                                        target = candidate
                                        closestTargetDistSq = rawDistSq
                                        closestTargetScore = score
                                    end
                                elseif not closestTargetScore or score < closestTargetScore then
                                    target = candidate
                                    closestTargetDistSq = rawDistSq
                                    closestTargetScore = score
                                end
                            end
                        end
                    end
    
                    if target and closestTargetDistSq then
                        local closestTargetDist = math.sqrt(closestTargetDistSq)
                        -- This trys to detect if units in the platoon are getting blocked by terrain without consuming alot of compute. 
                        if lofCheckCount < 1 and unitRange > 10 and closestTargetDistSq < unitRangeSq then
                            --LOG('Checking if terrain is blocking shots')
                            local altMoveMade = false
                            local muzzlePos = StateUtils.GetDFWeaponPos(unit)
                            local weaponArc = unit['rngdata'].WeaponArc or 'low'
                            local targetPos = target:GetPosition()
                            local targetHeightPos = {targetPos[1], targetPos[2] + 1,  targetPos[3]}
                            
                            if aiBrain:CheckBlockingTerrain(muzzlePos, targetHeightPos, weaponArc) then
                                
                                local potentialPos, count = NavUtils.GetPositionsInRadius('Water', targetPos, unitRange - 5)
                                if potentialPos and count > 0 then
                                    --LOG('looking at alternative positions for naval unit to fire from, count is '..tostring(count))
                                    -- make the start offset random so that all the units dont pick the same pos
                                    local startOffset = math.random(1, count)
                                    for i = 1, count do
                                        -- Calculate the index using your modulo helper
                                        local index = RUtils.modulo(startOffset + i, count) + 1
                                        local testPos = potentialPos[index]
                                        local testMuzzle = {testPos[1], muzzlePos[2], testPos[3]}
                                        
                                        if not aiBrain:CheckBlockingTerrain(testMuzzle, targetHeightPos, weaponArc) then
                                            --LOG('we have a position to fire from '..tostring(repr(testPos)))
                                            IssueClearCommands({unit})
                                            IssueMove({unit}, testPos)
                                            altMoveMade = true
                                            break
                                        end
                                    end
                                end
                            end
                            if altMoveMade then
                                --LOG('altMoveMade, increment lofCheckCount by 1')
                                lofCheckCount = lofCheckCount + 1
                                continue
                            end
                        end
                        lofCheckCount = lofCheckCount + 1
                        if unitRole ~= 'MissileShip' and unitRole ~= 'Cruiser' and closestTargetDistSq > (unitRangeSq + 400) then
                            if not approxThreat then
                                approxThreat = RUtils.GrabPosDangerRNG(aiBrain, unitPos, self.EnemyRadius * 0.7, self.EnemyRadius, true, true, false)
                            end
    
                            if aiBrain.BrainIntel.SuicideModeActive or (approxThreat.allyTotal and approxThreat.enemyTotal and approxThreat.allyTotal > approxThreat.enemyTotal) then
                                IssueClearCommands({unit})
                                IssueMove({unit}, target:GetPosition())
                                continue
                            end
                        end
    
                        if unitRole == 'Cruiser' then
                            --LOG('NavalZoneControl cruiser the unit role, weapon arc is '..tostring(unit['rngdata'].WeaponArc))
                            local platoonMaxRange = self['rngdata'].MaxPlatoonWeaponRange or 0
                            local unitMaxRange = unitRange or 0
                            local platoonAA = (self.CurrentPlatoonThreatAntiAir or 0)
                            local platoonAS = (self.CurrentPlatoonThreatDirectFireAntiSurface or 0)
    
                            if platoonMaxRange > unitMaxRange + 1 and platoonAA and platoonAS and platoonAA > platoonAS * 1.25 then
                                --LOG('NavalZoneControl cruiser is performing kite move, is terrain blocking '..tostring(aiBrain:CheckBlockingTerrain(unit:GetPosition(), target:GetPosition(), unit['rngdata'].WeaponArc)))
                                StateUtils.VariableKite(self, unit, target, nil, true)
                                continue
                            end
    
                            if approxThreat and approxThreat.allyTotal and approxThreat.enemyTotal and approxThreat.allyTotal > approxThreat.enemyTotal then
                                local intelRange = (unit['rngdata'].IntelRadius or unit['rngdata'].SonarRadius) or (unitMaxRange * 1.2)
                                local desired = math.min((self['rngdata'].MaxPlatoonWeaponRange or platoonMaxRange) - 2, intelRange + 5)
                                -- build a safe lerp dest similar to land loop behavior
                                --LOG('NavalZoneControl cruiser lerping, is terrain blocking '..tostring(aiBrain:CheckBlockingTerrain(unit:GetPosition(), target:GetPosition(), unit['rngdata'].WeaponArc)))
                                local dest = RUtils.lerpy(unitPos, target:GetPosition(), {closestTargetDist, math.max(desired, unitMaxRange)})
                                StateUtils.IssueNavigationMove(unit, dest)
                                continue
                            end
                        end
    
                        local skipKite = false
                        local targetRange = StateUtils.GetUnitMaxWeaponRange(target) or 10
                        local targetPos = target:GetPosition()
                        local targetCats = (target.Blueprint and target.Blueprint.CategoriesHash) and target.Blueprint.CategoriesHash or {}
    
                        if unitRole == 'MissileShip' then
                            if targetCats.DIRECTFIRE and targetCats.STRUCTURE and targetCats.DEFENSE then
                                if unitRange > targetRange and closestTargetDistSq and closestTargetDistSq > unitRange * unitRange + 25 then
                                    skipKite = true
                                    if not unit:IsUnitState("Attacking") then
                                        IssueClearCommands({unit})
                                        --LOG('NavalZoneControl missileship is attack, is terrain blocking '..tostring(aiBrain:CheckBlockingTerrain(unit:GetPosition(), target:GetPosition(), unit['rngdata'].WeaponArc)))
                                        IssueAttack({unit}, target)
                                    end
                                end
                            end
                        end
    
                        if not skipKite then
                            if approxThreat and approxThreat.allyTotal and approxThreat.enemyTotal and approxThreat.allyTotal > approxThreat.enemyTotal * 1.5 and (not targetCats.INDIRECTFIRE) and targetCats.MOBILE and (unitRange <= targetRange) then
                                --LOG('NavalZoneControl is aggressive move, unit id is '..tostring(unit.UnitId))
                                IssueClearCommands({unit})
                                IssueAggressiveMove({unit}, targetPos)
                                continue
                            else
                                --LOG('NavalZoneControl is performing kite, unit id is '..tostring(unit.UnitId))
                                StateUtils.VariableKite(self, unit, target, nil, true)
                                continue
                            end
                        else
                            if unitRole == 'Shield' and closestTargetDist then
                                local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, unit, unitPos, target) or RUtils.lerpy(unitPos, targetPos, {closestTargetDist, closestTargetDist - (self['rngdata'].MaxDirectFireRange or self['rngdata'].MaxPlatoonWeaponRange) + 4})
                                StateUtils.IssueNavigationMove(unit, shieldPos)
                                continue
                            elseif unitRole == 'Stealth' and closestTargetDist then
                                local movePos = RUtils.lerpy(unitPos, targetPos, {closestTargetDist, closestTargetDist - self['rngdata'].MaxPlatoonWeaponRange})
                                StateUtils.IssueNavigationMove(unit, movePos)
                                continue
                            elseif unitRole == 'Scout' and closestTargetDist then
                                local movePos = RUtils.lerpy(unitPos, targetPos, {closestTargetDist, closestTargetDist - (self['rngdata'].IntelRange or self['rngdata'].MaxPlatoonWeaponRange) })
                                StateUtils.IssueNavigationMove(unit, movePos)
                                continue
                            end
                        end
                    end
                end
            end
    
            coroutine.yield(40)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

}

---@param data { Behavior: 'AIBehavior' }
---@param units Unit[]
AssignToUnitsMachine = function(data, platoon, units)
    if units and not table.empty(units) then
        -- meet platoon requirements
        import("/lua/sim/navutils.lua").Generate()
        import("/lua/sim/markerutilities.lua").GenerateExpansionMarkers()
        -- create the platoon
        setmetatable(platoon, AIPlatoonNavalZoneControlBehavior)
        platoon.PlatoonData = data.PlatoonData
        local platoonUnits = platoon:GetPlatoonUnits()
        if platoonUnits then
            for _, unit in platoonUnits do
                IssueClearCommands({unit})
                unit.PlatoonHandle = platoon
                if not platoon.machinedata then
                    platoon.machinedata = {name = 'ZoneControlNaval',id=unit.EntityId}
                end
            end
        end
        -- start the behavior
        platoon:OnUnitsAddedToPlatoon()
        local aiBrain = platoon:GetBrain()
        if aiBrain.RNGDEBUG then
            platoon.VisualizeEnabled = true
            import('/mods/RNGAI/lua/AI/RNGDebug.lua').RegisterPlatoonForVisualization(platoon)
        end
        ChangeState(platoon, platoon.Start)
    end
end

---@param data { Behavior: 'AIPlatoonNavalZoneControlBehavior' }
---@param units Unit[]
StartZoneControlThreads = function(brain, platoon)
    brain:ForkThread(ZoneControlPositionThread, platoon)
    brain:ForkThread(StateUtils.ZoneUpdate, platoon)
    brain:ForkThread(ThreatThread, platoon)
end

---@param aiBrain AIBrain
---@param platoon AIPlatoon
ZoneControlPositionThread = function(aiBrain, platoon)
    while aiBrain:PlatoonExists(platoon) do
        local platBiasUnit = RUtils.GetPlatUnitEnemyBias(aiBrain, platoon)
        if platBiasUnit and not platBiasUnit.Dead then
            platoon.Pos=platBiasUnit:GetPosition()
        else
            platoon.Pos=platoon:GetPlatoonPosition()
        end
        coroutine.yield(5)
    end
end

ThreatThread = function(aiBrain, platoon)
    while aiBrain:PlatoonExists(platoon) do
        if IsDestroyed(platoon) then
            return
        end
        local currentPlatoonCount = 0
        local platoonUnits = platoon:GetPlatoonUnits()
        for _, unit in platoonUnits do
            currentPlatoonCount = currentPlatoonCount + 1
        end
        if currentPlatoonCount > platoon.PlatoonLimit then
            platoon.PlatoonFull = true
        else
            platoon.PlatoonFull = false
        end
        platoon.CurrentPlatoonThreatDirectFireAntiSurface = platoon:CalculatePlatoonThreat('Surface', categories.DIRECTFIRE)
        platoon.CurrentPlatoonThreatIndirectFireAntiSurface = platoon:CalculatePlatoonThreat('Surface', categories.INDIRECTFIRE)
        platoon.CurrentPlatoonThreatAntiSurface = platoon.CurrentPlatoonThreatDirectFireAntiSurface + platoon.CurrentPlatoonThreatIndirectFireAntiSurface
        platoon.CurrentPlatoonThreatAntiNavy = platoon:CalculatePlatoonThreat('Sub', categories.ALLUNITS)
        platoon.CurrentPlatoonThreatAntiAir = platoon:CalculatePlatoonThreat('Air', categories.ALLUNITS)
        coroutine.yield(25)
    end
end