-- Connected Discord-GitHub
--!strict
--[[
	Controller (client): turns the keys into an ice slide.

	The ice tip flies ahead of the feet and is steered by where the camera looks (plus the move
	keys). The body rides the slide that the tip has just laid, a fixed distance behind it, so the
	feet are always on ice that already exists. While riding, the Humanoid is in its Physics state
	and the stance is written by Pose from the real motion.

	The body is driven by velocity: each frame a LinearVelocity is told the speed that lands the
	root exactly on its place on the slide by the end of the physics step. (A rigid AlignPosition
	was tried first: it tops out near 70 studs/s and the body fell behind in boosts.)

		Toggle key: start / stop.   Jump: leap off with a flip.   Boost key: go faster.
		Move keys: forward = faster, back = slower, left / right = carve away from the camera aim.
		Camera key: cutscene camera angles on / off while riding.
		Demo key: the character flies a set run by itself, filmed with the cutscene angles.

	The mouse is locked and hidden while riding (RideCam); moving it turns the aim.
]]
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Config = require(script.Parent.Config)
local Ribbon = require(script.Parent.Ribbon)
local Pose = require(script.Parent.Pose)
local SlideFX = require(script.Parent.SlideFX)
local VFX = require(script.Parent.VFX)
local Net = require(script.Parent.Net)
local Replica = require(script.Parent.Replica)
local Demo = require(script.Parent.Demo)
local RideCam = require(script.Parent.RideCam)

local MOVE, ICE, KEYS, POSE = Config.Move, Config.Ice, Config.Keys, Config.Pose
local UP = Vector3.yAxis

type RideState = "idle" | "riding" | "stopping"
type FinishMode = "stand" | "jump" | "abort"

local Controller = {}

local player = Players.LocalPlayer
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true

-- who we are driving
local character: Model? = nil
local humanoid: Humanoid? = nil
local root: BasePart? = nil
local rideHeight = 3
local pose: Pose.Pose? = nil
local fx: SlideFX.SlideFX? = nil
local attach: Attachment? = nil
local drive: LinearVelocity? = nil
local alignOri: AlignOrientation? = nil
local bodyParts: { BasePart } = {}
local bodySolid: { boolean } = {}

-- the slide
local state: RideState = "idle"
local ribbon: Ribbon.Ribbon? = nil
local ribbons: { Ribbon.Ribbon } = {}
local headPos, headDir, headUp = Vector3.zero, -Vector3.zAxis, UP
local angVel = Vector3.zero
local blocked = false
local speed, sPlayer, prevS = 0, 0, 0
local rideCF = CFrame.identity
local rideTan, rideUp = -Vector3.zAxis, UP
local sentRings = 0
local lastStop = -10
local lastJump = -10

-- feel
local boostHeld = false
local boosting = false
local lastBoostFx = -10 -- the boost burst, sound and lens kick play at most once in 0.8 s
local boostAmount = 0
local lean = 0 -- side force, -1 .. 1 (+ = turning right)
local bankSigned = 0
local poseWeight = 0
local demoOn = false
local filmOn = Config.Demo.Film
local rideVel = Vector3.zero
local accelSmooth = Vector3.zero
local signals = { side = 0, fore = 0, twist = 0, load = 0, energy = 0, reach = nil :: Vector3? }
local restSignals = { side = 0, fore = 0, twist = 0, load = 0, energy = 0, reach = nil :: Vector3? }

-- after a jump off: the leap, then the landing
local air = "none" -- none | leap | land
local airAt = 0

-- what the cameras read
local view: RideCam.View = {
	active = false, speed = 0, lean = 0, energy = 0, bank = 0,
	accel = Vector3.zero, tan = -Vector3.zAxis, up = UP, pos = Vector3.zero, tip = Vector3.zero,
}

local stats = { posError = 0, soleError = 0, stepMs = 0, frames = 0 }
Controller.stats = stats

local function clock(): number
	return os.clock()
end

local function updateFilter(): ()
	local list: { Instance } = { Ribbon.container(), VFX.world() }
	if character then
		table.insert(list, character)
	end
	for _, other in Players:GetPlayers() do
		if other ~= player and other.Character then
			table.insert(list, other.Character)
		end
	end
	rayParams.FilterDescendantsInstances = list
	SlideFX.ignore(list)
	RideCam.ignore(list)
end

local function dirFrom(yaw: number, pitch: number): Vector3
	local c = math.cos(pitch)
	return Vector3.new(-math.sin(yaw) * c, math.sin(pitch), -math.cos(yaw) * c)
end

-- Where the player wants to go: the mouse aim, swung by the left / right keys.
local function wantedAim(strafe: number): (number, number)
	local yaw, pitch = RideCam.aim()
	yaw -= strafe * math.rad(MOVE.StrafeAngle)
	local limit = math.rad(MOVE.PitchLimit)
	return yaw, math.clamp(pitch, -limit, limit)
end

-- Bends the wanted aim so the tip flares out over the ground and slides along walls.
local function shape(yaw: number, pitch: number): Vector3
	local flat = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
	local limit = math.rad(MOVE.PitchLimit)

	-- Checking the ground ahead
	-- Look at the ground in front of the ice to make sure
	-- it starts moving upward before reaching higher terrain.
	local ahead = Workspace:Raycast(headPos + flat * MOVE.GroundLookAhead + UP * 8, -UP * 500, rayParams)
	if ahead then
		local floorY = ahead.Position.Y + MOVE.GroundClearance
		local minPitch = math.atan2(floorY - headPos.Y, MOVE.GroundLookAhead)
		if pitch < minPitch then
			pitch = math.min(minPitch, limit)
		end
	end
	local under = Workspace:Raycast(headPos + UP * 3, -UP * 6, rayParams)
	if under and headPos.Y < under.Position.Y + 0.02 then
		headPos = Vector3.new(headPos.X, under.Position.Y + 0.02, headPos.Z)
		pitch = math.max(pitch, math.rad(3))
	end

	local dir = dirFrom(yaw, pitch)
	blocked = false
	local wall = Workspace:Spherecast(headPos + UP * 1.6, 1.2, dir * MOVE.WallLookAhead, rayParams)
	if wall and wall.Normal.Y < 0.55 then
		local n = wall.Normal
		-- Moving along a wall
		-- Remove the movement going directly into the wall
		-- so the ice can continue moving along its surface.
		local slid = dir - n * dir:Dot(n)
		if slid.Magnitude < 0.2 then
			slid = n:Cross(UP)
		end
		local w = math.clamp((1 - wall.Distance / MOVE.WallLookAhead) * 1.6, 0, 1)
		dir = dir:Lerp(slid.Unit, w).Unit
		blocked = wall.Distance < 0.6
	end
	return dir
end

---------------------------------------------------------------------------------------------------
-- holding the body on the slide

--[[ In its Physics state the Humanoid makes every limb solid. A body held on the slide must not
	also fight the ice it stands on, so nothing of it collides while riding. ]]
local function ghostBody(): ()
	for _, part in bodyParts do
		if part.CanCollide then
			part.CanCollide = false
		end
	end
end

local function solidBody(): ()
	for i, part in bodyParts do
		if part.Parent then
			part.CanCollide = bodySolid[i]
		end
	end
	table.clear(bodyParts)
	table.clear(bodySolid)
end

local function release(): ()
	solidBody()
	if drive then
		drive:Destroy()
		drive = nil
	end
	if alignOri then
		alignOri:Destroy()
		alignOri = nil
	end
	if attach then
		attach:Destroy()
		attach = nil
	end
end

local function queueRings(r: Ribbon.Ribbon): ()
	for g = sentRings + 1, r.count do
		Net.queueRing(r.pos[g], r.tan[g], r.up[g], r.energy[g])
	end
	sentRings = r.count
end

---------------------------------------------------------------------------------------------------
-- start / stop

-- mode: "stand" (came to rest on the ice), "jump" (leapt off), "abort" (died, respawned, left)
local function finish(mode: FinishMode): ()
	if state == "idle" then
		return
	end
	local t = clock()
	local r = ribbon
	local wasRiding = state == "riding"
	state = "idle"
	lastStop = t
	boosting = false
	view.active = false
	demoOn = false
	RideCam.finish(mode == "jump")
	if r and not r.frozen then
		r:freeze(t)
	end
	if r then
		queueRings(r)
	end
	if wasRiding then
		Net.sendStop(mode == "jump" and "jump" or "cut")
	end
	ribbon = nil
	release()
	local char, hum, rt = character, humanoid, root
	if hum and rt and hum.Parent and rt.Parent and hum.Health > 0 then
		hum.AutoRotate = true
		rt.AssemblyAngularVelocity = Vector3.zero
		if mode == "jump" then
			local v = rideTan * (speed * MOVE.JumpOffForward) + UP * MOVE.JumpOffUp
			rt.AssemblyLinearVelocity = v
			hum:ChangeState(Enum.HumanoidStateType.Jumping)
			task.defer(function(): ()
				if rt.Parent then
					rt.AssemblyLinearVelocity = v
				end
			end)
			-- the leap: flip off the ice in a burst of chips, frost trailing from hands and feet
			if pose then
				pose:leapStart(t)
				air = "leap"
				airAt = t
			end
			SlideFX.burst(nil, "IceLeap", CFrame.lookAlong(rideCF.Position - rideUp * rideHeight, rideTan, rideUp))
			if char then
				SlideFX.leapTrails(char, 0.8)
			end
			RideCam.kick("leap")
		else
			rt.AssemblyLinearVelocity = rideTan * math.min(speed, 4)
			hum:ChangeState(Enum.HumanoidStateType.GettingUp)
		end
	end
	if fx then
		fx:finish(mode)
		fx = nil
	end
end

local function requestStop(): ()
	local r = ribbon
	if state ~= "riding" or not r then
		return
	end
	local t = clock()
	r:freeze(t)
	state = "stopping"
	boosting = false
	r:crown(r.count, "tip", r.headPos, r.headTan, r.headUp, t)
	queueRings(r)
	Net.sendStop("stop")
	if fx then
		fx:burst("IceStop", CFrame.lookAlong(r.headPos, r.headTan, r.headUp))
		fx:tipDone()
	end
end

local function begin(): ()
	local char, hum, rt = character, humanoid, root
	if state ~= "idle" or not char or not hum or not rt or not rt.Parent then
		return
	end
	if hum.Health <= 0 or hum.SeatPart then
		return
	end
	local t = clock()
	if t - lastStop < MOVE.RestartCooldown then
		return
	end
	if hum.RigType == Enum.HumanoidRigType.R15 then
		rideHeight = hum.HipHeight + rt.Size.Y * 0.5
	else
		rideHeight = rt.Size.Y * 0.5 + 2
	end
	updateFilter()
	pose = Pose.new(char)
	air = "none"

	local feet = rt.Position - UP * rideHeight
	local grounded = false
	local ground = Workspace:Raycast(rt.Position, -UP * (rideHeight + 1.5), rayParams)
	if ground then
		grounded = true
		feet = Vector3.new(feet.X, ground.Position.Y + 0.02, feet.Z)
	end

	-- the ride camera takes over here; the aim starts from where the player's camera was looking
	view.pos, view.tan, view.tip = rt.Position, rt.CFrame.LookVector, feet
	RideCam.begin(view, demoOn and filmOn, grounded)

	local yaw, pitch
	if demoOn then
		local look = rt.CFrame.LookVector
		Demo.reset(math.atan2(-look.X, -look.Z), feet)
		yaw, pitch = Demo.step(0, feet)
	else
		yaw, pitch = wantedAim(0)
	end
	if grounded then
		pitch = math.max(pitch, 0)
	end
	local dir = dirFrom(yaw, pitch)
	headPos = feet
	headDir = dir
	headUp = (UP - dir * dir.Y).Unit
	angVel = Vector3.zero
	local vel = rt.AssemblyLinearVelocity
	speed = math.clamp(vel:Dot(dir), MOVE.StartSpeed, MOVE.MaxSpeed)
	sPlayer, prevS = 0, 0
	boostAmount, lean, bankSigned = 0, 0, 0
	rideTan, rideUp = dir, headUp
	rideCF = CFrame.lookAlong(feet + headUp * rideHeight, dir, headUp)
	rideVel = Vector3.zero
	accelSmooth = Vector3.zero
	if pose then
		pose:kick(t, 0.45)
	end

	local seed = math.random(1, 1000000)
	local r = Ribbon.new(seed, rayParams, { crumble = SlideFX.crumble, spikeFall = SlideFX.spikeFall, spikeGrow = SlideFX.spikeGrow })
	ribbon = r
	table.insert(ribbons, r)
	r:setHead(headPos, headDir, headUp, 0, t)
	if grounded then
		r:crown(1, "ground", feet, dir, UP, t)
	end
	sentRings = 0
	Net.sendStart(seed, feet, dir, headUp, grounded)

	table.clear(bodyParts)
	table.clear(bodySolid)
	for _, d in char:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(bodyParts, d)
			table.insert(bodySolid, d.CanCollide)
		end
	end
	hum.AutoRotate = false
	hum:ChangeState(Enum.HumanoidStateType.Physics)
	ghostBody()
	local a = Instance.new("Attachment")
	a.Name = "IceSlideAttach"
	a.Parent = rt
	local lv = Instance.new("LinearVelocity")
	lv.Name = "IceSlideDrive"
	lv.Attachment0 = a
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	lv.ForceLimitsEnabled = false
	lv.VectorVelocity = Vector3.zero
	lv.Parent = rt
	local ao = Instance.new("AlignOrientation")
	ao.Name = "IceSlideOrientation"
	ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
	ao.Attachment0 = a
	ao.RigidityEnabled = false
	ao.Responsiveness = 70
	ao.MaxTorque = math.huge
	ao.MaxAngularVelocity = math.huge
	ao.CFrame = rt.CFrame
	ao.Parent = rt
	attach, drive, alignOri = a, lv, ao

	state = "riding"
	local riderFx = SlideFX.new(char)
	fx = riderFx
	riderFx:burst(grounded and "IceStart" or "IceCatch", CFrame.lookAlong(feet, dir, UP))

	view.active = true
	view.speed, view.lean, view.energy, view.bank = speed, 0, 0, 0
	view.accel, view.tan, view.up, view.pos, view.tip = Vector3.zero, dir, headUp, rt.Position, headPos
end

---------------------------------------------------------------------------------------------------
-- every frame while on the ice

local function ride(r: Ribbon.Ribbon, rt: BasePart, dt: number, t: number): ()
	ghostBody()

	-- the move keys / left stick: forward and back change the speed, left and right carve
	local throttle, strafe = 0, 0
	if not UserInputService:GetFocusedTextBox() then
		if UserInputService:IsKeyDown(Enum.KeyCode.W) or UserInputService:IsKeyDown(Enum.KeyCode.Up) then
			throttle += 1
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.S) or UserInputService:IsKeyDown(Enum.KeyCode.Down) then
			throttle -= 1
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.D) or UserInputService:IsKeyDown(Enum.KeyCode.Right) then
			strafe += 1
		end
		if UserInputService:IsKeyDown(Enum.KeyCode.A) or UserInputService:IsKeyDown(Enum.KeyCode.Left) then
			strafe -= 1
		end
	end
	if UserInputService.GamepadEnabled then
		for _, input in UserInputService:GetGamepadState(Enum.UserInputType.Gamepad1) do
			if input.KeyCode == Enum.KeyCode.Thumbstick1 then
				if math.abs(input.Position.Y) > 0.2 then
					throttle += input.Position.Y
				end
				if math.abs(input.Position.X) > 0.2 then
					strafe += input.Position.X
				end
			end
		end
	end

	if state == "riding" then
		local yaw, pitch, wantBoost
		if demoOn then
			yaw, pitch, wantBoost = Demo.step(dt, headPos)
			throttle = 0
		else
			yaw, pitch = wantedAim(strafe)
			wantBoost = boostHeld
		end
		if wantBoost and not boosting and t - lastBoostFx > 0.8 then
			lastBoostFx = t
			if fx then
				fx:burst("IceBoost", CFrame.lookAlong(rideCF.Position - rideUp * rideHeight, rideTan, rideUp))
			end
			if pose then
				pose:kick(t, 0.22)
			end
			RideCam.kick("boost")
		end
		boosting = wantBoost
		local desired = shape(yaw, pitch)

		-- turn the tip towards the aim: limited rate, eased in and out
		local headSpeedRef = math.max(speed, 20)
		local axis = headDir:Cross(desired)
		local sinA = axis.Magnitude
		local cosA = headDir:Dot(desired)
		if sinA < 1e-4 and cosA < 0 then
			axis, sinA = headUp, 1
		end
		local angle = math.atan2(sinA, cosA)
		local maxRate = math.min(math.rad(MOVE.TurnRateMax), MOVE.SideForceMax / headSpeedRef)
		local wantRate = math.min(angle * MOVE.TurnResponse * 0.55, maxRate)
		local wantOmega = sinA > 1e-5 and (axis / axis.Magnitude) * wantRate or Vector3.zero
		angVel = angVel:Lerp(wantOmega, 1 - math.exp(-dt * MOVE.TurnResponse))
		local w = angVel.Magnitude
		if w > 1e-5 then
			headDir = CFrame.fromAxisAngle(angVel / w, w * dt):VectorToWorldSpace(headDir).Unit
		end

		-- the tip keeps its lead over the feet
		local lead = r.headS - sPlayer
		-- Keeping the ice in front of the player
		-- Increase the distance between the player and the ice tip
		-- based on the current speed, while keeping it within limits.
		local leadTarget = math.clamp(speed * MOVE.LeadTime, MOVE.LeadMin, MOVE.LeadMax)
		local headSpeed = math.max(speed + (leadTarget - lead) * MOVE.LeadCatchUp, 6)

		-- bank into the turn like a banked track
		local side = angVel:Cross(headDir * headSpeed)
		local level = UP - headDir * headDir.Y
		level = level.Magnitude > 0.05 and level.Unit or headUp
		local wantUp = UP * MOVE.BankGravity + side
		wantUp -= headDir * wantUp:Dot(headDir)
		wantUp = wantUp.Magnitude > 1e-3 and wantUp.Unit or level
		local bank = math.acos(math.clamp(wantUp:Dot(level), -1, 1))
		local bankMax = math.rad(MOVE.BankMax)
		if bank > bankMax then
			wantUp = level:Lerp(wantUp, bankMax / bank).Unit
		end
		headUp = headUp:Lerp(wantUp, 1 - math.exp(-dt * MOVE.BankResponse))
		headUp -= headDir * headUp:Dot(headDir)
		headUp = headUp.Magnitude > 1e-3 and headUp.Unit or level

		if blocked then
			requestStop()
		else
			headPos += headDir * (headSpeed * dt)
			r:setHead(headPos, headDir, headUp, boostAmount, t)
		end
	end

	-- speed: chase the target, gain in dives, pay in climbs
	local _, slopeTan = r:sample(sPlayer)
	if state == "riding" then
		local target = MOVE.CruiseSpeed
		if boosting then
			target = MOVE.BoostSpeed
		elseif throttle > 0.35 then
			target = MOVE.FastSpeed
		elseif throttle < -0.35 then
			target = MOVE.SlowSpeed
		end
		speed += ((target - speed) * MOVE.SpeedResponse - MOVE.SlopePull * slopeTan.Y) * dt
		speed = math.clamp(speed, MOVE.MinSpeed, MOVE.MaxSpeed)
		local limit = r.headS - (ICE.HeadTaper + 1.5)
		sPlayer = math.min(sPlayer + speed * dt, math.max(limit, sPlayer))
	elseif state == "stopping" then
		local stopS = r.headS - MOVE.StopDistance
		local left = stopS - sPlayer
		if left <= 0.1 or speed < 1 then
			finish("stand")
			return
		end
		speed = math.min(speed, math.sqrt(2 * MOVE.StopBrake * left) + 1.5)
		sPlayer = math.min(sPlayer + speed * dt, stopS)
	end
	boostAmount += ((boosting and 1 or 0) - boostAmount) * (1 - math.exp(-dt * 5))

	-- where the body rides, and what it feels there (its real acceleration)
	local pos, tan, up = r:sample(sPlayer)
	local step = math.max(dt, 1e-3)
	local velNow = tan * ((sPlayer - prevS) / step)
	prevS = sPlayer
	local accel = (velNow - rideVel) / step
	rideVel = velNow
	if accel.Magnitude > 400 then
		accel = accel.Unit * 400
	end
	accelSmooth = accelSmooth:Lerp(accel, 1 - math.exp(-dt * 10))
	local right = tan:Cross(up)
	lean = math.clamp(accelSmooth:Dot(right) / POSE.SideForceFull, -1, 1)
	rideTan, rideUp = tan, up
	-- Aligning the player with the ice
	-- Position the character slightly above the ice and
	-- rotate it according to the direction and tilt of the path.
	rideCF = CFrame.lookAlong(pos + up * rideHeight, tan, up)
	local levelRight = tan:Cross(UP)
	if levelRight.Magnitude > 0.05 then
		levelRight = levelRight.Unit
		local levelUp = levelRight:Cross(tan)
		bankSigned = math.atan2(up:Dot(levelRight), up:Dot(levelUp))
	end
	if drive and alignOri then
		-- Moving the player to the next position
		-- Calculate the velocity required to reach the target position.
		-- The further behind the player is, the more correction is needed.
		local need = (rideCF.Position - rt.Position) / step
		if need.Magnitude > 900 then
			need = need.Unit * 900
		end
		drive.VectorVelocity = need
		alignOri.CFrame = rideCF
	end

	poseWeight = math.min(1, poseWeight + dt / POSE.BlendIn)
	if pose then
		local tipTurn = state == "riding" and angVel:Dot(up) or 0
		signals.side, signals.fore, signals.twist = Pose.balance(rideCF, accelSmooth, tipTurn)
		signals.load = math.clamp(accelSmooth:Dot(up) / 130, -1, 1.4)
		signals.energy = boostAmount
		signals.reach = r.headPos
		pose:apply(rideCF, rideHeight, poseWeight, signals, dt, t)
		stats.soleError = math.max(stats.soleError, pose.lastSoleError)
	end

	local surface = CFrame.lookAlong(pos, tan, up)
	if fx then
		fx:update(dt, CFrame.lookAlong(r.headPos, r.headTan, r.headUp), surface, speed, lean, boostAmount, state == "riding")
	end

	view.speed, view.lean, view.energy, view.bank = speed, lean, boostAmount, bankSigned
	view.accel, view.tan, view.up, view.pos, view.tip = accelSmooth, tan, up, rideCF.Position, r.headPos

	queueRings(r)
	Net.flush(t, false)
end

-- after a jump off: the flip in the air, then a planted landing
local function airborne(dt: number, t: number): ()
	local hum, rt = humanoid, root
	if not pose or not hum or not rt or not rt.Parent or hum.Health <= 0 then
		air = "none"
		poseWeight = 0
		return
	end
	local e = t - airAt
	if air == "leap" then
		-- hold the spread fall for a while, then hand back to the normal falling animation
		local w = e < 2.6 and 1 or math.max(0, 1 - (e - 2.6) / 0.3)
		pose:applyLeap(w, t)
		poseWeight = 0
		if w <= 0 then
			air = "none"
		elseif e > 0.18 and hum.FloorMaterial ~= Enum.Material.Air then
			air = "land"
			airAt = t
			pose:kick(t, 0.75)
			local ground = Workspace:Raycast(rt.Position, -UP * (rideHeight + 3), rayParams)
			local at = ground and ground.Position or (rt.Position - UP * rideHeight)
			SlideFX.burst(nil, "IceLand", CFrame.new(at))
			RideCam.kick("land")
		end
	elseif air == "land" then
		-- knees take the landing in the riding stance, then the body stands up
		local w = e < 0.06 and (0.4 + 0.6 * e / 0.06) or (e < 0.2 and 1 or math.max(0, 1 - (e - 0.2) / 0.3))
		if w > 0 then
			pose:apply(rt.CFrame, rideHeight, w, restSignals, dt, t)
		else
			air = "none"
		end
	end
end

local function update(dt: number): ()
	local t0 = os.clock()
	local t = clock()
	dt = math.min(dt, 0.1)
	if state ~= "idle" then
		local hum, rt, r = humanoid, root, ribbon
		if not character or not hum or not rt or not rt.Parent or hum.Health <= 0 or not r then
			finish("abort")
		else
			ride(r, rt, dt, t)
		end
	elseif air ~= "none" then
		airborne(dt, t)
	elseif poseWeight > 0 then
		-- let go of the stance smoothly after the ride
		poseWeight = math.max(0, poseWeight - dt / POSE.BlendOut)
		local rt = root
		if pose and rt and rt.Parent and poseWeight > 0 then
			pose:apply(rt.CFrame, rideHeight, poseWeight, restSignals, dt, t)
		end
	end
	for i = #ribbons, 1, -1 do
		local r = ribbons[i]
		r:step(t)
		if r.dead then
			table.remove(ribbons, i)
		end
	end
	Replica.step(dt, t)
	SlideFX.step(dt)
	stats.stepMs = math.max(stats.stepMs * 0.98, (os.clock() - t0) * 1000)
	stats.frames += 1
	if Config.DEBUG and stats.frames % 10 == 0 then
		-- numbers for tuning and checks, readable from outside as attributes on the player
		local spare, total = Ribbon.stats()
		player:SetAttribute("IceState", state)
		player:SetAttribute("IceAir", air)
		player:SetAttribute("IceSpeed", speed)
		player:SetAttribute("IcePosError", stats.posError)
		player:SetAttribute("IceSoleError", stats.soleError)
		player:SetAttribute("IceStepMs", stats.stepMs)
		player:SetAttribute("IceChunks", total)
		player:SetAttribute("IceSpare", spare)
		player:SetAttribute("IceRibbons", #ribbons)
		player:SetAttribute("IceLean", lean)
		player:SetAttribute("IceSide", signals.side)
		player:SetAttribute("IceFore", signals.fore)
	end
end

-- after physics: how well the body followed (kept for tuning and checks)
local function measure(): ()
	local rt = root
	if state ~= "idle" and rt and rt.Parent then
		stats.posError = math.max(stats.posError * 0.97, (rt.Position - rideCF.Position).Magnitude)
	end
end

---------------------------------------------------------------------------------------------------

local function bindCharacter(char: Model): ()
	if state ~= "idle" then
		finish("abort")
	end
	poseWeight = 0
	air = "none"
	pose = nil
	character = char
	humanoid = char:WaitForChild("Humanoid", 10) :: Humanoid?
	root = char:WaitForChild("HumanoidRootPart", 10) :: BasePart?
	local hum = humanoid
	if hum then
		hum.Died:Connect(function(): ()
			if character == char then
				air = "none"
				if state ~= "idle" then
					finish("abort")
				end
			end
		end)
	end
end

function Controller.toggle(): ()
	if state == "idle" then
		begin()
	elseif state == "riding" then
		requestStop()
	end
end

function Controller.setDemo(on: boolean): ()
	if on then
		if state == "idle" then
			demoOn = true
			begin()
			if state == "idle" then
				demoOn = false -- could not start
			end
		end
	elseif demoOn then
		demoOn = false
		if state == "riding" then
			requestStop()
		end
	end
end

function Controller.jumpOff(): ()
	if state ~= "idle" then
		local t = clock()
		if t - lastJump > 0.3 then
			lastJump = t
			finish("jump")
		end
	end
end

function Controller.state(): (RideState, number, number)
	return state, speed, sPlayer
end

function Controller.start(): ()
	Ribbon.prewarm()
	SlideFX.init()
	Replica.init(rayParams)

	if player.Character then
		task.spawn(bindCharacter, player.Character)
	end
	player.CharacterAdded:Connect(bindCharacter)
	player.CharacterRemoving:Connect(function(char: Model): ()
		if character == char then
			if state ~= "idle" then
				finish("abort")
			end
			character, humanoid, root, pose = nil, nil, nil, nil
			poseWeight = 0
			air = "none"
		end
	end)

	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean): ()
		if processed then
			return
		end
		local key = input.KeyCode
		if key == KEYS.Toggle or key == KEYS.PadToggle then
			if demoOn then
				Controller.setDemo(false)
			else
				Controller.toggle()
			end
		elseif key == KEYS.Boost or key == KEYS.PadBoost then
			boostHeld = true
		elseif key == KEYS.Demo then
			Controller.setDemo(not demoOn)
		elseif key == KEYS.Camera then
			-- cutscene angles on / off; the choice is remembered for the automatic run
			if state ~= "idle" then
				RideCam.setCinematic(not RideCam.cinematic())
				if demoOn then
					filmOn = RideCam.cinematic()
				end
			end
		end
	end)
	UserInputService.InputEnded:Connect(function(input: InputObject): ()
		local key = input.KeyCode
		if key == KEYS.Boost or key == KEYS.PadBoost then
			boostHeld = false
		end
	end)
	UserInputService.JumpRequest:Connect(function(): ()
		Controller.jumpOff()
	end)

	RunService.PreSimulation:Connect(update)
	RunService.PostSimulation:Connect(measure)
end

return Controller
