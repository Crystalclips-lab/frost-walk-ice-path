--!strict
--[[
	RideCam (client): the camera for the whole ride. It takes the camera from Roblox when a slide
	starts and hands it back when the rider is off the ice.

	Mouse-look: the mouse is locked and its arrow hidden, and moving it turns the aim. The aim is
	what steers the ice tip (Controller reads it), and the camera is built around it:

		framing     over the shoulder and above the line of the aim: the rider sits in the lower left
		            third and the ice tip sits at the centre of the screen, clear of the body
		weight      a spring that carries the rider's own speed: the camera holds its place at any
		            steady speed, the rider pulls ahead while speeding up and drifts back when braking
		swing       slides to the inside of a turn and looks a little towards the tip
		roll        tilts with the bank of the slide        drift  a slow hand-held sway
		lens        exactly the player's own field of view at the start; it only widens with speed,
		            dives, turns and boosts, and narrows a little in a climb
		wind        speed lines at the edges of the view when going fast

	The cutscene angles (Director) run through this same camera: RideCam.setCinematic(true).
	Studio's free camera (Shift+P) is left alone while it is on.
]]
local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Config = require(script.Parent.Config)
local VFX = require(script.Parent.VFX)
local Director = require(script.Parent.Director)

local CAM, MOVE = Config.Camera, Config.Move
local STEP = "IceSlideCamera"
local UP = Vector3.yAxis

local RideCam = {}

export type View = {
	active: boolean, -- on the ice right now
	speed: number,
	lean: number, -- side force -1..1 (+ = turning right)
	energy: number, -- boost 0..1
	bank: number, -- signed bank of the slide, radians
	accel: Vector3, -- the rider's acceleration (world)
	tan: Vector3, -- the way the rider is going
	up: Vector3,
	pos: Vector3, -- the rider's root
	tip: Vector3, -- the ice tip
}

local view: View? = nil
local phase = "off" -- off | ride | out
local blendT, blendTime = 0, 0.6 -- gliding in from another camera position
local fromCF, fromFov = CFrame.identity, 70
local outT, outTime = 0, 0.5
local aimYaw, aimPitch = 0, 0
local zoom = 1
local userZoom = 12.5
local baseFov = 70
local fov = 70
local pivot, pivotVel, lastTarget = Vector3.zero, Vector3.zero, Vector3.zero
local reach = 1 -- the player's own zoom before the ride, as a share of Roblox's default
local side, roll = 0, 0
local punch, jolt = 0, 0
local cine = false
local freecam = false
local byAction, byKey = false, false
local shiftP = -10
local lastWritten: CFrame? = nil
local savedIcon = true
local lastCF = CFrame.identity
local frame = 0
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true
local wind: Instance? = nil
local windStreams: { VFX.Stream } = {}
local sensitivity = 1
local mouseLocked, lockedAt = false, 0

local function dirFrom(yaw: number, pitch: number): Vector3
	local c = math.cos(pitch)
	return Vector3.new(-math.sin(yaw) * c, math.sin(pitch), -math.cos(yaw) * c)
end

local function smooth(x: number): number
	x = math.clamp(x, 0, 1)
	return x * x * (3 - 2 * x)
end

local function riderPos(v: View): Vector3
	local character = Players.LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root.Position
	end
	return v.pos
end

local function dropWind()
	if wind then
		wind:Destroy()
		wind = nil
	end
	table.clear(windStreams)
end

local function freeMouse()
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = savedIcon
	mouseLocked = false
end

local function stop()
	phase = "off"
	local cam = Workspace.CurrentCamera
	if not freecam then
		cam.CameraType = Enum.CameraType.Custom
		cam.FieldOfView = baseFov
	end
	freeMouse()
	dropWind()
	lastWritten = nil
	RunService:UnbindFromRenderStep(STEP)
end

local function glideFrom(cf: CFrame, f: number, seconds: number)
	fromCF, fromFov = cf, f
	blendT, blendTime = 0, seconds
end

local function step(dt: number)
	local v = view
	local cam = Workspace.CurrentCamera
	if not v or not cam then
		return
	end
	frame += 1

	-- Studio's free camera (Shift+P) owns the view while it is on. Two signs of it: its key actions
	-- are bound, or right after Shift+P something else moved the camera from where this script left it.
	local was = freecam
	if frame % 6 == 0 then
		byAction = next(ContextActionService:GetBoundActionInfo("FreecamKeyboard")) ~= nil
	end
	local written = lastWritten
	if not byKey and written and os.clock() - shiftP < 1.5 and (cam.CFrame.Position - written.Position).Magnitude > 0.05 then
		byKey = true
	end
	if byKey and cam.CameraType == Enum.CameraType.Custom then
		byKey = false -- Roblox's own camera is running, so the free camera is not
	end
	freecam = byAction or byKey
	if was and not freecam then
		glideFrom(cam.CFrame, cam.FieldOfView, 0.5)
	end

	-- the aim: mouse, or the right stick
	local menu = GuiService.MenuIsOpen
	if phase == "ride" and not freecam and not menu then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
		if not mouseLocked then
			mouseLocked, lockedAt = true, os.clock()
		end
		local d = UserInputService:GetMouseDelta()
		if os.clock() - lockedAt < 0.12 then
			d = Vector2.zero -- the pointer jumping to the centre as it locks is not the player steering
		end
		aimYaw -= d.X * math.rad(CAM.MouseDegrees) * sensitivity
		aimPitch -= d.Y * math.rad(CAM.MouseDegrees) * 0.77 * sensitivity
		if UserInputService.GamepadEnabled then
			for _, input in UserInputService:GetGamepadState(Enum.UserInputType.Gamepad1) do
				if input.KeyCode == Enum.KeyCode.Thumbstick2 then
					local p = input.Position
					if math.abs(p.X) > 0.15 then
						aimYaw -= p.X * math.rad(CAM.StickDegrees) * dt
					end
					if math.abs(p.Y) > 0.15 then
						aimPitch += p.Y * math.rad(CAM.StickDegrees) * 0.65 * dt
					end
				end
			end
		end
		local limit = math.rad(MOVE.PitchLimit)
		aimPitch = math.clamp(aimPitch, -limit, limit)
	elseif menu or freecam then
		freeMouse()
	end

	local function ease(rate: number): number
		return 1 - math.exp(-dt * rate)
	end
	local here = riderPos(v)
	local aim = dirFrom(aimYaw, aimPitch)
	local flat = Vector3.new(aim.X, 0, aim.Z)
	flat = flat.Magnitude > 0.05 and flat.Unit or -Vector3.zAxis
	local right = flat:Cross(UP)
	local aimUp = right:Cross(aim)

	-- weight: a critically damped spring that already carries the rider's velocity. At a steady
	-- speed the camera holds its place exactly; the rider only pulls ahead while speeding up and
	-- drifts back towards the lens while braking. Firm sideways, soft along the travel direction.
	-- (Solved exactly for the frame, so a long frame cannot make it overshoot.)
	local tan = v.tan
	local goal = here + UP * CAM.PivotUp
	local moved = goal - lastTarget
	if moved.Magnitude > 60 then -- a respawn or a teleport
		pivot, pivotVel, lastTarget, moved = goal, Vector3.zero, goal, Vector3.zero
	end
	local goalVel = moved / math.max(dt, 1 / 240)
	local e, de = pivot - lastTarget, pivotVel - goalVel
	lastTarget = goal
	local function settle(x: Vector3, dx: Vector3, w: number): (Vector3, Vector3)
		local decay = math.exp(-w * dt)
		local temp = (dx + x * w) * dt
		return (x + temp) * decay, (dx - temp * w) * decay
	end
	local eAlong, deAlong = tan * e:Dot(tan), tan * de:Dot(tan)
	local lag, lagVel = settle(eAlong, deAlong, CAM.FollowAlong)
	local off, offVel = settle(e - eAlong, de - deAlong, CAM.FollowAcross)
	-- the rider may pull ahead by LagMax, but only drifts back towards the lens by LagIn (closer than
	-- that and the feet leave the bottom of the picture)
	lag = tan * math.clamp(lag:Dot(tan), -CAM.LagMax, CAM.LagIn)
	pivot = goal + lag + off
	pivotVel = goalVel + lagVel + offVel

	local riding = phase == "ride" and v.active
	local speed = riding and v.speed or 0
	local k = math.clamp((speed - MOVE.StartSpeed - 4) / (MOVE.CruiseSpeed - MOVE.StartSpeed - 4), 0, 1)
	local k2 = math.clamp((speed - MOVE.CruiseSpeed) / (MOVE.BoostSpeed - MOVE.CruiseSpeed), 0, 1.3)
	local dive = riding and math.max(0, -tan.Y) or 0
	local climb = riding and math.max(0, tan.Y) or 0
	local lean = riding and v.lean or 0
	local energy = riding and v.energy or 0

	side += (lean * CAM.Swing - side) * ease(2.6)
	local maxRoll = math.rad(CAM.RollMax)
	local wantRoll = riding and math.clamp(-v.bank * CAM.RollShare, -maxRoll, maxRoll) or 0
	roll += (wantRoll - roll) * ease(5)
	punch *= math.exp(-dt * 4.5)
	jolt *= math.exp(-dt * 9)

	-- the lens: the player's own field of view at rest; speed, dives, turns and boosts open it up
	local wantFov = baseFov + CAM.FovCruise * k + CAM.FovFast * k2 + CAM.FovDive * dive * k - CAM.FovClimb * climb * k + CAM.FovTurn * math.abs(lean)
	fov += (wantFov - fov) * ease(CAM.FovResponse)

	local target: CFrame
	local lens = fov + punch
	if cine and phase == "ride" then
		local offset, look, shotFov = Director.step(dt, { pos = here, tan = tan, tip = v.tip, lean = v.lean, speed = v.speed })
		local from = here + offset
		local at = here + look
		if (at - from).Magnitude < 0.5 then
			at = from + tan
		end
		target = CFrame.lookAt(from, at)
		lens = shotFov + CAM.FovFast * 0.4 * k2 + punch
	else
		-- The chase rig. The camera sits on an arc above the line of the aim and off to one side, so
		-- the rider is low and left in the picture and the tip is at the centre, in the clear. The
		-- arc flattens in a steep dive or climb, where the aim itself already tilts the view.
		local elevation = math.rad(CAM.Elevation) * (1 - CAM.ElevationDive * math.max(0, -aim.Y) - CAM.ElevationClimb * math.max(0, aim.Y))
		local dist = CAM.Distance * reach * zoom + CAM.DistanceBoost * energy
		local clock = os.clock()
		local swayX = math.noise(clock * 0.21, 4.7) * 2 * CAM.Drift
		local swayY = math.noise(clock * 0.17, 8.3) * 1.2 * CAM.Drift
		local from = pivot + (aimUp * math.sin(elevation) - aim * math.cos(elevation)) * dist + right * (CAM.Shoulder + side + swayX) + UP * swayY
		local ahead = aim * CAM.LookAhead + aimUp * CAM.LookUp
		local toTip = v.tip - here
		if toTip.Magnitude < 60 then
			ahead = ahead:Lerp(toTip, CAM.TipPull) -- look a little towards where the ice is going
		end
		target = CFrame.lookAt(from, pivot + ahead)
	end

	if phase == "out" then
		-- hand back: glide to exactly where Roblox's own camera will pick up
		outT += dt
		local look = dirFrom(aimYaw, math.clamp(aimPitch, math.rad(-50), math.rad(5)) - math.rad(10))
		local rest = CFrame.lookAlong(here + UP * 1.5 - look * userZoom, look)
		local b = smooth(outT / outTime)
		target = fromCF:Lerp(rest, b)
		lens = fromFov + (baseFov - fromFov) * b + punch
		if b >= 1 then
			if not freecam then
				cam.CFrame = rest
			end
			stop()
			return
		end
	elseif blendT < blendTime then
		blendT += dt
		local b = smooth(blendT / blendTime)
		target = fromCF:Lerp(target, b)
		lens = fromFov + (lens - fromFov) * b
	end

	if freecam then
		return
	end

	-- keep out of walls
	local reach = target.Position - here
	if reach.Magnitude > 1 then
		local hit = Workspace:Raycast(here, reach, rayParams)
		if hit then
			target = target.Rotation + (hit.Position - reach.Unit * 0.6)
		end
	end
	local now = os.clock()
	local shake = math.noise(now * 21, 3.3) * math.rad(CAM.BoostShake) * energy + math.noise(now * 37, 9.1) * math.rad(1.4) * jolt
	local cf = target * CFrame.Angles(0, 0, roll + shake)
	cam.CameraType = Enum.CameraType.Scriptable
	cam.CFrame = cf
	cam.Focus = CFrame.new(here)
	cam.FieldOfView = lens
	lastCF = target
	lastWritten = cf

	-- speed lines ride in front of the lens, one strip at each edge of the view
	local windK = (riding and not cine) and math.clamp((speed - CAM.WindFrom) / 40, 0, 1.2) or 0
	if windK > 0 then
		if not wind then
			wind = VFX.rig("IceWind")
			if wind then
				VFX.streams(wind, windStreams)
			end
		end
		local w = wind
		if w then
			local left, rightPart = w:FindFirstChild("L"), w:FindFirstChild("R")
			if left and left:IsA("BasePart") then
				left.CFrame = cf * CFrame.new(-9.5, 0, -15)
			end
			if rightPart and rightPart:IsA("BasePart") then
				rightPart.CFrame = cf * CFrame.new(9.5, 0, -15)
			end
			for _, s in windStreams do
				VFX.feed(s, s.perSecond * windK * dt)
			end
		end
	end
end

--[[ Takes the camera for a ride. `v` is kept and read every frame; the caller keeps it up to date.
	grounded: the slide starts on the floor (the aim is lifted a little so it takes off). ]]
function RideCam.begin(v: View, cinematic: boolean, grounded: boolean)
	local cam = Workspace.CurrentCamera
	local wasOff = phase == "off"
	view = v
	if wasOff then
		baseFov = cam.FieldOfView
		savedIcon = UserInputService.MouseIconEnabled
		userZoom = math.clamp((cam.CFrame.Position - cam.Focus.Position).Magnitude, 0.5, 60)
		zoom = 1
		fov = baseFov
		side, roll, punch, jolt = 0, 0, 0, 0
		reach = math.clamp(userZoom / 12.5, 0.75, 1.6)
		local ok, value = pcall(function()
			return UserSettings():GetService("UserGameSettings").MouseSensitivity
		end)
		sensitivity = (ok and typeof(value) == "number" and value > 0) and value or 1
	end
	local look = cam.CFrame.LookVector
	aimYaw = math.atan2(-look.X, -look.Z)
	aimPitch = math.clamp(math.asin(math.clamp(look.Y, -1, 1)) + math.rad(CAM.StartLift), math.rad(-25), math.rad(40))
	if grounded then
		aimPitch = math.max(aimPitch, math.rad(CAM.GroundLift))
	end
	pivot = riderPos(v) + UP * CAM.PivotUp
	lastTarget = pivot
	local character = Players.LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	pivotVel = (root and root:IsA("BasePart")) and root.AssemblyLinearVelocity or Vector3.zero
	cine = cinematic
	if cinematic then
		Director.reset({ pos = v.pos, tan = v.tan, tip = v.tip, lean = 0, speed = v.speed }, cam.CFrame, cam.FieldOfView)
	end
	glideFrom(cam.CFrame, cam.FieldOfView, CAM.BlendIn)
	phase = "ride"
	if wasOff then
		RunService:BindToRenderStep(STEP, Enum.RenderPriority.Camera.Value + 1, step)
	end
end

-- The ride is over: glide back to Roblox's own camera. slow = take longer (after a leap).
function RideCam.finish(slow: boolean)
	if phase ~= "ride" then
		return
	end
	phase = "out"
	outT, outTime = 0, slow and CAM.BlendOutLeap or CAM.BlendOut
	fromCF, fromFov = lastCF, Workspace.CurrentCamera.FieldOfView
end

-- Where the player is aiming: yaw and pitch in radians (yaw 0 = towards -Z, positive = left).
function RideCam.aim(): (number, number)
	return aimYaw, aimPitch
end

function RideCam.setAim(yaw: number, pitch: number)
	aimYaw, aimPitch = yaw, pitch
end

function RideCam.cinematic(): boolean
	return cine
end

-- Cutscene angles on or off (during a ride it glides between the two).
function RideCam.setCinematic(on: boolean)
	if on == cine then
		return
	end
	cine = on
	local v = view
	if phase == "ride" and v then
		local cam = Workspace.CurrentCamera
		if on then
			Director.reset({ pos = riderPos(v), tan = v.tan, tip = v.tip, lean = v.lean, speed = v.speed }, cam.CFrame, cam.FieldOfView)
		end
		glideFrom(lastCF, cam.FieldOfView, 0.7)
	end
end

-- A short kick of the lens: "boost", "leap" or "land".
function RideCam.kick(kind: string)
	if kind == "boost" then
		punch = math.max(punch, CAM.FovPunch)
	elseif kind == "leap" then
		punch = math.max(punch, CAM.FovPunch * 0.8)
	elseif kind == "land" then
		jolt = 1
	end
end

-- Things the camera may pass through (the rider, the ice).
function RideCam.ignore(list: { Instance })
	rayParams.FilterDescendantsInstances = list
end

-- Shift+P is Studio's free camera key.
UserInputService.InputBegan:Connect(function(input)
	if input.KeyCode == Enum.KeyCode.P and (UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)) then
		if byKey then
			byKey = false
		else
			shiftP = os.clock()
		end
	end
end)

-- Mouse wheel = closer / further while riding.
UserInputService.InputChanged:Connect(function(input, processed)
	if phase == "ride" and not processed and input.UserInputType == Enum.UserInputType.MouseWheel then
		zoom = math.clamp(zoom * (1 - 0.1 * input.Position.Z), 0.55, 2.4)
	end
end)

return RideCam
