local AIPlatoonRNG = import("/mods/rngai/lua/ai/statemachines/platoon-base-rng.lua").AIPlatoonRNG
local AIAttackUtils = import('/lua/AI/aiattackutilities.lua')
local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local NavUtils = import('/lua/sim/NavUtils.lua')
local StateUtils = import('/mods/RNGAI/lua/AI/StateMachineUtilities.lua')

local Random = Random
local IsDestroyed = IsDestroyed

local RNGGETN = table.getn
local RNGTableEmpty = table.empty
local RNGINSERT = table.insert
local RNGSORT = table.sort
local RNGMAX = math.max

local PlatoonExists = moho.aibrain_methods.PlatoonExists
local GetNumUnitsAroundPoint = moho.aibrain_methods.GetNumUnitsAroundPoint

---@class AIPlatoonNavalCombatBehavior : AIPlatoon
AIPlatoonNavalCombatBehavior = Class(AIPlatoonRNG) {

    PlatoonName = 'NavalCombatBehavior',
    Debug = true,

    Start = State {

        StateName = 'Start',

        --- Initial state of any state machine
        ---@param self AIPlatoonNavalCombatBehavior
        Main = function(self)

            self:LogDebug(string.format('Welcome to the NavalCombatBehavior StateMachine'))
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
            self.Home = aiBrain.BuilderManagers[self.LocationType].Position
            self.ScoutSupported = true
            self.ScoutUnit = false
            self.atkPri = {}
            self.CurrentPlatoonThreat = false
            self.PlatoonLimit = self.PlatoonData.PlatoonLimit or 18
            self.ZoneType = self.PlatoonData.ZoneType or 'control'
            StartZoneControlThreads(aiBrain, self)
            self:ChangeState(self.DecideWhatToDo)
            return

        end,
    },

    DecideWhatToDo = State {

        StateName = 'DecideWhatToDo',

        --- The platoon searches for a target
        ---@param self AIPlatoonNavalCombatBehavior
        Main = function(self)
            if IsDestroyed(self) then
                return
            end
            local aiBrain = self:GetBrain()
            --self:LogDebug(string.format('DecideWhatToDo for Naval Zone Combat'))
            local threat
            local currentStatus = aiBrain.GridPresence:GetInferredStatus(self.Pos)
            if self.CurrentPlatoonThreatAntiSurface > 0 then
                threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, true, true, false)
            else
                threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, false, true, false)
            end
            if threat.allyTotal and threat.enemyTotal and threat.allyTotal*1.1 < threat.enemyTotal then
                --self:LogDebug(string.format('Current status at position is '..tostring(currentStatus)))
            end
            local threatRequiresRetreat = threat.allySub and threat.enemySub and threat.enemyrange > 0
            and (threat.allySub*1.1 < threat.enemySub and threat.enemyrange >= self['rngdata'].MaxPlatoonWeaponRange or threat.allySub*1.3 < threat.enemySub) and currentStatus ~= 'Allied'
            or threat.allySub and threat.enemySub and threat.allySurface and threat.enemySurface and threat.enemyrange > 0 and (threat.allySurface*1.1 < threat.enemySurface
            and threat.allySub*1.1 < threat.enemySub and threat.enemyrange >= self['rngdata'].MaxPlatoonWeaponRange or threat.allySub*1.3 < threat.enemySub and threat.allySurface*1.1 < threat.enemySurface) and currentStatus ~= 'Allied'

            local target
            if not target then
                --self:LogDebug(string.format('Checking for simple target'))
                if StateUtils.SimpleNavalTarget(self,aiBrain) then
                    local primaryTarget = self.targetcandidates[1]
                    local bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(
                        self, aiBrain, primaryTarget
                    )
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
                        self.BuilderData = {
                            Position = bufferPosition,
                            CutOff = 225,
                        }
                        self.dest = bufferPosition
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end

            if threatRequiresRetreat then
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos, true)
                local basePos = aiBrain.BuilderManagers[closestBase].Position
                local bx = self.Pos[1] - basePos[1]
                local bz = self.Pos[3] - basePos[3]
                local baseDistance = bx * bx + bz * bz
                if baseDistance > 900 then
                    self:ChangeState(self.Retreating)
                    return
                end
            end
            local hx = self.Pos[1] - self.Home[1]
            local hz = self.Pos[3] - self.Home[3]
            local homeDistance = hx * hx + hz * hz
            if homeDistance > 10000 then
                --LOG('DecideWhatToDo Look for priority points ')
                local acuSnipeUnit = RUtils.CheckACUSnipe(aiBrain, 'AirAntiNavy')
                if acuSnipeUnit then
                    if not acuSnipeUnit.Dead then
                        local acuTargetPosition = acuSnipeUnit:GetPosition()
                        if NavUtils.CanPathTo(self.MovementLayer, self.Pos, acuTargetPosition) then
                            self.BuilderData = {
                                AttackTarget = acuSnipeUnit,
                                Position = acuTargetPosition,
                                CutOff = 400,
                            }
                            self:ChangeState(self.Navigating)
                            return
                        end
                    end
                end
            end
            if not target then
                local targetCandidates, targetApproachPositions
                local searchFilter = (categories.NAVAL + categories.AMPHIBIOUS + categories.HOVER + categories.HOVER + categories.STRUCTURE) - categories.INSIGNIFICANTUNIT
                if self.CurrentPlatoonThreatAntiSurface == 0 then
                    targetCandidates, targetApproachPositions = StateUtils.GetClosestTargetByIMAP(aiBrain, self, self.Home, 'Naval', searchFilter, 'AntiSub', 'Sub')
                else
                    targetCandidates, targetApproachPositions = StateUtils.GetClosestTargetByIMAP(aiBrain, self, self.Home, 'Naval', searchFilter, 'AntiSub', 'Water')
                end
                if not targetCandidates then
                    coroutine.yield(2)
                    if IsDestroyed(self) then
                        return
                    end
                end
                if targetCandidates then
                    --self:LogDebug(string.format('targetCandidates return, looking for closest target'))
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
                                tmpDistance = tmpDistance*m['rngdata'].machineworth
                            end
                            if not closestTarget or tmpDistance < closestTarget then
                                target = m
                                closestTargetPos = enemyPos
                                closestAttackPosition = (targetApproachPositions and targetApproachPositions[m.EntityId]) or enemyPos
                                closestTarget = tmpDistance
                            end
                        end
                    end
                    local bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(
                        self, aiBrain, target, closestTargetPos
                    )
                    if not targetSafe then
                        coroutine.yield(2)
                        if IsDestroyed(self) then
                            return
                        end
                    end
                    if targetSafe and NavUtils.CanPathTo(self.MovementLayer, self.Pos, closestAttackPosition) then
                        local rx = self.Pos[1] - closestAttackPosition[1]
                        local rz = self.Pos[3] - closestAttackPosition[3]
                        local posDistance = rx * rx + rz * rz
                        if posDistance > 6400 then
                            --self:LogDebug(string.format('Moving to target'))
                            self.BuilderData = {
                                AttackTarget = target,
                                Position = closestAttackPosition,
                                CutOff = 400
                            }
                            self.dest = self.BuilderData.Position
                            self:ChangeState(self.Navigating)
                            return
                        else
                            --self:LogDebug(string.format('target is close, combat loop'))
                            self.targetcandidates = {target}
                            self:ChangeState(self.CombatLoop)
                            return
                        end
                    elseif bufferPosition and NavUtils.CanPathTo(self.MovementLayer, self.Pos, bufferPosition) then
                        self.BuilderData = {
                            Position = bufferPosition,
                            CutOff = 225,
                        }
                        self.dest = bufferPosition
                        self:ChangeState(self.Navigating)
                        return
                    end
                else
                    --self:LogDebug(string.format('No targetCandidate table'))
                end
            end
            local markerLocations = RUtils.AIGetMassMarkerLocations(aiBrain, false, true)
            if not table.empty(markerLocations) then
                local playableArea = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetPlayableAreaRNG()
                local massMarkers = {}
                for _, v in markerLocations do
                    if v.Position[1] > playableArea[1] and v.Position[1] < playableArea[3] and v.Position[3] > playableArea[2] and v.Position[3] < playableArea[4] then
                        if v.type == 'Mass' then
                            local rx = self.Pos[1] - v.Position[1]
                            local rz = self.Pos[3] - v.Position[3]
                            local posDistance = rx * rx + rz * rz
                            table.insert(massMarkers, {Position = v.Position, Distance = posDistance })
                        end
                    end
                end
                table.sort(massMarkers, function(a, b) return a.Distance < b.Distance end)
                local bestMarkerThreat = 0
                local bestMarker
                local bestDistSq = 99999999
                -- find best threat at the closest distance
                for _,marker in massMarkers do
                    if self.LastMarker[1] and marker.Position[1] == self.LastMarker[1][1] and marker.Position[3] == self.LastMarker[1][3] then
                        continue
                    end
                    if NavUtils.CanPathTo(self.MovementLayer, self.Pos, marker.Position) then
                        local markerThreat
                        local enemyThreat
                        markerThreat = aiBrain:GetThreatAtPosition(marker.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'Economy')
                        if self.MovementLayer == 'Water' then
                            enemyThreat = aiBrain:GetThreatAtPosition(marker.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiSub')
                        else
                            enemyThreat = aiBrain:GetThreatAtPosition(marker.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiSub')
                            enemyThreat = enemyThreat + aiBrain:GetThreatAtPosition(marker.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, 'AntiSurface')
                        end
                        if enemyThreat > 0 and markerThreat then
                            markerThreat = markerThreat / enemyThreat
                        end
        
                        if markerThreat < bestMarkerThreat then
                            bestDistSq = marker.Distance
                            bestMarker = marker
                            bestMarkerThreat = markerThreat
                        elseif markerThreat == bestMarkerThreat then
                            if marker.Distance < bestDistSq then
                                bestDistSq = marker.Distance
                                bestMarker = marker
                                bestMarkerThreat = markerThreat
                            end
                        end
                    end
                end
                if bestMarker then
                    local rx = self.Pos[1] - closestTargetPos[1]
                    local rz = self.Pos[3] - closestTargetPos[3]
                    local posDistance = rx * rx + rz * rz
                    if posDistance > 6400 then
                        self.BuilderData = {
                            Position = bestMarker.Position,
                            CutOff = 400
                        }
                        self.dest = self.BuilderData.Position
                        self:ChangeState(self.Navigating)
                        return
                    else
                        if StateUtils.SimpleNavalTarget(self,aiBrain) then
                            --self:LogDebug(string.format('DecideWhatToDo found simple target'))
                            self:ChangeState(self.CombatLoop)
                            return
                        end
                        return
                    end
                end
            else
                --self:LogDebug(string.format('No under water extractors found'))
            end
            if currentStatus == 'Hostile' then
                --self:LogDebug(string.format('No attack position found and in hostile territory, should we look for a platoon to merge with'))
                coroutine.yield(25)
                self:ChangeState(self.Retreating)
                return
            end
            --self:LogDebug(string.format('DecideWhatToDo nohing to do, loop again'))
            local idleDestination = StateUtils.GetIdleNavalDestinationRNG(self)
            if idleDestination then
                self.BuilderData = idleDestination
                self:ChangeState(self.Navigating)
                return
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
        ---@param self AIPlatoonNavalCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            if not self.BuilderData.Position then
                self:LogWarning('Naval attack platoon has no path to position')
            end
            --self:LogDebug(string.format('Navigating platoon'))
            local searchRange
            if self['rngdata'].MaxDirectFireRange then
                searchRange = math.max(self['rngdata'].MaxDirectFireRange, self.EnemyRadius)
            else
                searchRange = self.EnemyRadius
            end
            local attackPosition = self.BuilderData.Position
            local attackTarget = self.BuilderData.AttackTarget
            local idleFallback = self.BuilderData.IdleFallback
            local reinforcePlatoon = self.BuilderData.ReinforcePlatoon
            self.dest = attackPosition
            local bAggroMove = self.PlatoonData.AggressiveMove or false
            local platUnits = self:GetPlatoonUnits()
            local categoryList = self.PlatoonData.PrioritizedCategories or { categories.NAVAL }
            IssueClearCommands(platUnits)
            local waypoint, length
            local endPoint = false
            local navigateDistanceCutOff = math.max((self['rngdata'].MaxPlatoonWeaponRange * self['rngdata'].MaxPlatoonWeaponRange), 900)
            while not IsDestroyed(self) do
                local origin = self:GetPlatoonPosition()
                local platoonUnits = self:GetPlatoonUnits()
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
                if attackTarget and not attackTarget.Dead then
                    attackPosition = attackTarget:GetPosition()
                end
                if idleFallback then
                    local dx = origin[1] - attackPosition[1]
                    local dz = origin[3] - attackPosition[3]
                    if dx * dx + dz * dz <= 100 then
                        if reinforcePlatoon then
                            StateUtils.MergeIntoTargetPlatoonRNG(self, reinforcePlatoon)
                        end
                        self.BuilderData = {}
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                end
                waypoint, length = NavUtils.DirectionTo(self.MovementLayer, origin, attackPosition, 80)
                if waypoint == attackPosition then
                    local dx = origin[1] - attackPosition[1]
                    local dz = origin[3] - attackPosition[3]
                    endPoint = true
                    if not idleFallback and dx * dx + dz * dz < navigateDistanceCutOff then
                        self:AggressiveMoveToLocation(attackPosition)
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                    
                end
                -- navigate towards waypoint 
                if not waypoint then
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                if bAggroMove and not idleFallback then
                    self:AggressiveMoveToLocation(waypoint)
                else
                    self:MoveToLocation(waypoint, false)
                end
                local targetPosition
                local enemyUnitCount = GetNumUnitsAroundPoint(aiBrain, (categories.ANTINAVY + categories.NAVAL + categories.AMPHIBIOUS) - categories.SCOUT - categories.ENGINEER, self.Pos, searchRange, 'Enemy')
                if enemyUnitCount > 0 then
                    --self:LogDebug(string.format('Naval platoon found enemy unit'))
                    local target, acuInRange, acuUnit, totalThreat = RUtils.AIFindBrainTargetInCloseRangeRNG(aiBrain, self, self.Pos, 'Attack', searchRange, (categories.MOBILE * (categories.NAVAL + categories.AMPHIBIOUS) + categories.STRUCTURE * categories.ANTINAVY) - categories.AIR - categories.SCOUT - categories.WALL, categoryList, false)
                    IssueClearCommands(self:GetSquadUnits('Attack'))
                    local bufferPosition, targetSafe = false, false
                    if target and not target.Dead then
                        bufferPosition, targetSafe = StateUtils.HandleUnsafeNavalTargetRNG(
                            self, aiBrain, target, target:GetPosition()
                        )
                        if bufferPosition and NavUtils.CanPathTo(
                            self.MovementLayer, self.Pos, bufferPosition
                        ) then
                            self.BuilderData = {
                                Position = bufferPosition,
                                CutOff = 225,
                            }
                            self.dest = bufferPosition
                            self:ChangeState(self.Navigating)
                            return
                        end
                    end
                    --RNGLOG('* NavalAttackAIRNG while pathing platoon threat is '..self.CurrentPlatoonThreatAntiSurface..' total antisurface threat of enemy'..totalThreat['AntiSurface']..'total antinaval threat is '..totalThreat['AntiNaval'])
                    if not targetSafe and (self.CurrentPlatoonThreatAntiSurface < totalThreat['AntiSurface'] and self.CurrentPlatoonThreatAntiNavy < totalThreat['AntiNaval'] or self.CurrentPlatoonThreatAntiNavy < totalThreat['AntiNaval']) and (target and not target.Dead or acuUnit) then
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
                        local mergePlatoon, alternatePos = StateUtils.GetClosestPlatoonRNG(self,'NavalCombatBehavior', false, 122500)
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
                                        local merged = StateUtils.MergeWithNearbyPlatoonsRNG(self, 'NavalCombatBehavior', 65, 25, false)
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
                        if targetSafe then
                            self.BuilderData = {
                                AttackTarget = target,
                                Position = target:GetPosition(),
                                CutOff = 400
                            }
                            self.targetcandidates = {target}
                            self:ChangeState(self.CombatLoop)
                            return
                        else
                            self:ChangeState(self.DecideWhatToDo)
                            return
                        end
                    else
                        self:MoveToLocation(waypoint, false)
                        break
                    end
                end
                local wx = waypoint[1]
                local wz = waypoint[3]
                while not IsDestroyed(self) do
                    WaitTicks(20)
                    if IsDestroyed(self) then
                        return
                    end
                    local position = self:GetPlatoonPosition()
                    -- check if we're near our current waypoint
                    local dx = position[1] - wx
                    local dz = position[3] - wz
                    if dx * dx + dz * dz < navigateDistanceCutOff then
                        --LOG('close to waypoint position in second loop')
                        --LOG('distance is '..(dx * dx + dz * dz))
                        --LOG('CutOff is '..navigateDistanceCutOff)
                        if not endPoint then
                            IssueClearCommands(platoonUnits)
                        end
                        break
                    end
                    -- check for threats
                    WaitTicks(10)
                end
                WaitTicks(1)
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
        ---@param self AIPlatoonNavalCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local LocationType = self.PlatoonData.LocationType or 'MAIN'
            local platoonLimit = self.PlatoonData.PlatoonLimit or 18
            local mainBasePos
            local baseRetreat = false
            local mergeDistance = 122500
            if LocationType then
                mainBasePos = aiBrain.BuilderManagers[LocationType].Position
            else
                mainBasePos = aiBrain.BuilderManagers['MAIN'].Position
            end
            --self:LogDebug(string.format('Naval attack platoon ordered to retreat'))
            self:SetPlatoonFormationOverride('NoFormation')
            self:Stop()
            self:MoveToLocation(mainBasePos, false)
            --RNGLOG('Naval Retreat move back towards main base')
            coroutine.yield(60)
            --RNGLOG('Naval AI : Find platoon to merge with')
            if IsDestroyed(self) then
                return
            end
            local mergePlatoon, alternatePos = StateUtils.GetClosestPlatoonRNG(self,'NavalCombatBehavior', false, mergeDistance)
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
                    --self:LogDebug(string.format('base is too close, just try and merge with another platoon that is also at base'))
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
                        local tempPlatoon, tempPos = StateUtils.GetClosestPlatoonRNG(self,'NavalCombatBehavior', false, mergeDistance)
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
                            StateUtils.MergeWithNearbyPlatoonsRNG(self, 'NavalCombatBehavior', 65, 25, true)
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
                        local threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, true, false, false)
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
        setmetatable(platoon, AIPlatoonNavalCombatBehavior)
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
        ChangeState(platoon, platoon.Start)
    end
end

---@param data { Behavior: 'AIPlatoonNavalCombatBehavior' }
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