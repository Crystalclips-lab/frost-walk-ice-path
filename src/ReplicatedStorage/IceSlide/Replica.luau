--!strict
--[[
	Replica (client): draws the ice slides of the other players from what the server relays, and
	gives their characters the same stance and effects. Same Ribbon class, same seed, so everyone
	sees the same ice.
]]
local Players = game:GetService("Players")

local Config = require(script.Parent.Config)
local Ribbon = require(script.Parent.Ribbon)
local Net = require(script.Parent.Net)
local Pose = require(script.Parent.Pose)
local SlideFX = require(script.Parent.SlideFX)

local POSE = Config.Pose
local UP = Vector3.yAxis

local Replica = {}

type Rider = {
	ribbon: any,
	grounded: boolean,
	riding: boolean,
	character: Model?,
	root: BasePart?,
	rideHeight: number,
	pose: any,
	fx: any,
	weight: number,
	lastPos: Vector3?,
	lastVel: Vector3,
	accel: Vector3,
	signals: Pose.Signals,
}

local riders: { [number]: Rider } = {}
local fading: { any } = {} -- slides that only have to crumble away
local rayParams = RaycastParams.new()

local function retire(userId: number, now: number, mode: string)
	local rider = riders[userId]
	if not rider then
		return
	end
	rider.riding = false
	local ribbon = rider.ribbon
	if not ribbon.frozen then
		ribbon:freeze(now)
		if mode == "stop" and ribbon.count > 0 then
			ribbon:crown(ribbon.count, "tip", ribbon.headPos, ribbon.headTan, ribbon.headUp, now)
			if rider.fx then
				rider.fx:burst("IceStop", CFrame.lookAlong(ribbon.headPos, ribbon.headTan, ribbon.headUp))
			end
		end
	end
	if rider.fx then
		rider.fx:finish(mode)
		rider.fx = nil
	end
end

function Replica.onMessage(userId: any, op: any, a: any, b: any, c: any, d: any, e: any)
	if typeof(userId) ~= "number" then
		return
	end
	local now = os.clock()
	if op == Net.START then
		if typeof(a) ~= "number" or typeof(b) ~= "Vector3" or typeof(c) ~= "Vector3" then
			return
		end
		local previous = riders[userId]
		if previous then
			retire(userId, now, "cut")
			table.insert(fading, previous.ribbon)
		end
		local player = Players:GetPlayerByUserId(userId)
		local character = player and player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		local rideHeight = 3
		if humanoid and root and root:IsA("BasePart") and humanoid.RigType == Enum.HumanoidRigType.R15 then
			rideHeight = humanoid.HipHeight + root.Size.Y * 0.5
		end
		local rider: Rider = {
			ribbon = Ribbon.new(a, rayParams, { crumble = SlideFX.crumble, spikeFall = SlideFX.spikeFall, spikeGrow = SlideFX.spikeGrow }),
			grounded = e == true,
			riding = true,
			character = character,
			root = (root and root:IsA("BasePart")) and root or nil,
			rideHeight = rideHeight,
			pose = character and Pose.new(character) or nil,
			fx = character and SlideFX.new(character) or nil,
			weight = 0,
			lastPos = nil,
			lastVel = Vector3.zero,
			accel = Vector3.zero,
			signals = { side = 0, fore = 0, twist = 0, load = 0, energy = 0, reach = nil },
		}
		riders[userId] = rider
		if rider.fx then
			rider.fx:burst(rider.grounded and "IceStart" or "IceCatch", CFrame.lookAlong(b, c, UP))
		end
	elseif op == Net.RINGS then
		local rider = riders[userId]
		if not rider or not rider.riding or typeof(b) ~= "table" then
			return
		end
		local ribbon = rider.ribbon
		for i = 1, #b - 3, 4 do
			local pos, dir, up, energy = b[i], b[i + 1], b[i + 2], b[i + 3]
			if typeof(pos) == "Vector3" and typeof(dir) == "Vector3" and typeof(up) == "Vector3" and typeof(energy) == "number" then
				ribbon:pushRing(pos, dir, up, math.clamp(energy, 0, 1), now)
				if rider.grounded and ribbon.count == 1 then
					ribbon:crown(1, "ground", pos, dir, UP, now)
				end
			end
		end
	elseif op == Net.STOP then
		retire(userId, now, a == "stop" and "stop" or (a == "jump" and "jump" or "cut"))
	end
end

function Replica.init(params: RaycastParams)
	rayParams = params
	Net.init(Replica.onMessage)
	Players.PlayerRemoving:Connect(function(player)
		local rider = riders[player.UserId]
		if rider then
			retire(player.UserId, os.clock(), "cut")
			table.insert(fading, rider.ribbon)
			riders[player.UserId] = nil
		end
	end)
end

function Replica.step(dt: number, now: number)
	for userId, rider in riders do
		local ribbon = rider.ribbon
		ribbon:step(now)
		local root = rider.root
		local alive = root ~= nil and root.Parent ~= nil
		if alive and root then
			-- the stance and effects, from how the replicated body is really moving
			local target = rider.riding and 1 or 0
			rider.weight = math.clamp(rider.weight + (target > rider.weight and dt / POSE.BlendIn or -dt / (POSE.BlendOut * 2)), 0, 1)
			-- a body held on its slide reports no velocity of its own, so measure how it really moves
			local step = math.max(dt, 1e-3)
			local here = root.Position
			local vel = rider.lastPos and (here - rider.lastPos) / step or Vector3.zero
			rider.lastPos = here
			local raw = (vel - rider.lastVel) / step
			rider.lastVel = vel
			if raw.Magnitude > 400 then
				raw = raw.Unit * 400
			end
			rider.accel = rider.accel:Lerp(raw, 1 - math.exp(-dt * 8))
			local rideCF = root.CFrame
			local sig = rider.signals
			sig.side, sig.fore, sig.twist = Pose.balance(rideCF, rider.accel, 0)
			sig.load = math.clamp(rider.accel:Dot(rideCF.UpVector) / 130, -1, 1.4)
			sig.energy = ribbon.headEnergy
			sig.reach = rider.riding and ribbon.headPos or nil
			if rider.pose and rider.weight > 0 then
				rider.pose:apply(rideCF, rider.rideHeight, rider.weight, sig, dt, now)
			end
			if rider.fx then
				local feet = rideCF * CFrame.new(0, -rider.rideHeight, 0)
				local lean = math.clamp(rider.accel:Dot(rideCF.RightVector) / POSE.SideForceFull, -1, 1)
				rider.fx:update(dt, CFrame.lookAlong(ribbon.headPos, ribbon.headTan, ribbon.headUp), feet, vel.Magnitude, lean, ribbon.headEnergy, rider.riding)
			end
		end
		if ribbon.dead and not rider.riding and rider.weight <= 0 then
			riders[userId] = nil
		elseif not alive and not rider.riding then
			table.insert(fading, ribbon)
			riders[userId] = nil
		end
	end
	for i = #fading, 1, -1 do
		local ribbon = fading[i]
		ribbon:step(now)
		if ribbon.dead then
			table.remove(fading, i)
		end
	end
end

return Replica
