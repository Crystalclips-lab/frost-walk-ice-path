--!strict
--[[
	SlideFX (client): everything you see and hear around a rider that is not the ice itself.

	Per rider (the local player and every other player alike):
		tip     glow, flecks, crackle, mist and shards where the ice is being made, plus a cold light
		hand    glow on the casting hand and two beams from the hand to the tip
		feet    glints under the soles, a wake, spray thrown to the outside of a turn, lines in a boost
		trail   cold mist, glints and snow dust dropping off the fresh ice
		sound   rushing air by speed, a deeper roar in a boost, ice crackling at the tip

	Shared: the puff when old ice lets go, and real falling pieces (icicles and chips) that tumble
	down and break on the ground.
]]
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")

local VFX = require(script.Parent.VFX)
local Sfx = require(script.Parent.Sfx)

local SlideFX = {}
SlideFX.__index = SlideFX

local BURST_SOUND = {
	IceStart = "Start", IceCatch = "Catch", IceBoost = "Boost", IceStop = "Stop", IceLeap = "Leap", IceLand = "Land",
}
local ICE_COLOR = Color3.fromRGB(205, 235, 255)
local MAX_SHARDS = 48
local SHARD_GRAVITY = 90
local TRAIL_BEHIND = 7.5 -- the trail box rides this far behind the tip, where the slide is full width

---------------------------------------------------------------------------------------------------
-- falling pieces

type Shard = {
	part: BasePart,
	pos: Vector3,
	rot: CFrame,
	vel: Vector3,
	axis: Vector3,
	spin: number,
	age: number,
	life: number,
	groundY: number,
	size: Vector3,
}

local shards: { Shard } = {}
local shardPool: { BasePart } = {}
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true
local rng = Random.new()

local function takeShardPart(): BasePart
	local part = table.remove(shardPool)
	if not part then
		local w = Instance.new("WedgePart")
		w.Name = "IceShard"
		w.Anchored = true
		w.CanCollide = false
		w.CanQuery = false
		w.CanTouch = false
		w.CastShadow = false
		w.Material = Enum.Material.Ice
		w.Color = ICE_COLOR
		w.Transparency = 0.25
		w.Archivable = false
		part = w
	end
	return part :: BasePart
end

-- A wedge is thin along its +Y end, so +Y is the point of the piece.
local function spawnShard(base: Vector3, pointDir: Vector3, length: number, width: number)
	if #shards >= MAX_SHARDS then
		return
	end
	local side = pointDir:Cross(math.abs(pointDir.Y) < 0.9 and Vector3.yAxis or Vector3.xAxis).Unit
	local rot = CFrame.fromMatrix(Vector3.zero, side, pointDir)
	local pos = base + pointDir * (length * 0.5)
	local hit = Workspace:Raycast(pos, Vector3.new(0, -320, 0), rayParams)
	local part = takeShardPart()
	local size = Vector3.new(width * 0.7, length, width)
	part.Size = size
	part.CFrame = rot + pos
	part.Parent = VFX.world()
	table.insert(shards, {
		part = part,
		pos = pos,
		rot = rot,
		vel = Vector3.new(rng:NextNumber(-2.5, 2.5), rng:NextNumber(-1, 1.5), rng:NextNumber(-2.5, 2.5)),
		axis = rng:NextUnitVector(),
		spin = rng:NextNumber(1.5, 6.5),
		age = 0,
		life = 2.3,
		groundY = hit and hit.Position.Y or -1e9,
		size = size,
	})
end

-- Hook for Ribbon: an icicle or crystal lets go (kind 1 icicle, 2 rim crystal, 3 crown).
function SlideFX.spikeFall(base: Vector3, axis: Vector3, length: number, radius: number, kind: number)
	if kind == 2 and (#shards > MAX_SHARDS - 12 or rng:NextNumber() > 0.35) then
		return
	end
	spawnShard(base, axis, length, radius * 2)
end

-- how hard the rider nearest the listener is boosting; rim crystals read it to choose their note
local heat = 0

-- Hook for Ribbon: an icicle or crystal starts to grow. Rim crystals and crown crystals ring.
function SlideFX.spikeGrow(base: Vector3, kind: number, order: number)
	if kind == 3 then
		Sfx.crown(order, base)
	elseif kind == 2 then
		Sfx.pop(base, heat)
	end
end

-- Hook for Ribbon: one cross-section of old ice starts to crumble.
function SlideFX.crumble(pos: Vector3, right: Vector3, up: Vector3, tan: Vector3, halfW: number)
	local at = pos + right * (rng:NextNumber(-0.8, 0.8) * halfW) - up * 0.25
	VFX.stamp("IceCrumble", CFrame.new(at))
	Sfx.play("Crumble", pos)
	if rng:NextNumber() < 0.4 then
		local side = rng:NextNumber() < 0.5 and -1 or 1
		spawnShard(pos + right * (side * halfW * 0.85), (right * side + up * rng:NextNumber(-0.3, 0.6)).Unit, rng:NextNumber(0.5, 1.1), rng:NextNumber(0.3, 0.6))
	end
end

-- Moves the falling pieces. Call once a frame.
function SlideFX.step(dt: number)
	local i = 1
	while i <= #shards do
		local s = shards[i]
		s.age += dt
		s.vel += Vector3.new(0, -SHARD_GRAVITY * dt, 0)
		s.pos += s.vel * dt
		s.rot = CFrame.fromAxisAngle(s.axis, s.spin * dt) * s.rot
		local done = s.age >= s.life
		if s.pos.Y <= s.groundY + 0.2 then
			done = true
			local at = Vector3.new(s.pos.X, s.groundY + 0.1, s.pos.Z)
			VFX.stamp("IceShardHit", CFrame.new(at))
			Sfx.play("ShardHit", at)
		end
		if done then
			s.part.Parent = nil
			table.insert(shardPool, s.part)
			shards[i] = shards[#shards]
			shards[#shards] = nil
		else
			local left = s.life - s.age
			if left < 0.3 then
				s.part.Size = s.size * math.max(left / 0.3, 0.05)
			end
			s.part.CFrame = s.rot + s.pos
			i += 1
		end
	end
end

function SlideFX.init()
	Sfx.init()
	rayParams.FilterDescendantsInstances = { VFX.world() }
end

-- Things rays for falling pieces must ignore (the ice itself, characters).
function SlideFX.ignore(list: { Instance })
	local all = table.clone(list)
	table.insert(all, VFX.world())
	rayParams.FilterDescendantsInstances = all
end

---------------------------------------------------------------------------------------------------
-- one rider

function SlideFX.new(character: Model)
	local self = setmetatable({}, SlideFX)
	self.character = character
	self.streams = {} :: { VFX.Stream }
	self.head = VFX.rig("IceHead") :: BasePart?
	self.feet = VFX.rig("IceFeet") :: BasePart?
	self.trail = VFX.rig("IceTrail") :: BasePart?
	self.handAtt = nil :: Attachment?
	self.beams = {} :: { Beam }
	self.light = nil :: PointLight?
	self.lastHead = nil :: Vector3?
	self.tipOn = true
	self.alive = true
	self.lastLean = 0
	self.lastLight = -1

	for _, rig in { self.head, self.feet, self.trail } do
		if rig then
			VFX.streams(rig, self.streams)
		end
	end
	local head = self.head
	if head then
		self.light = head:FindFirstChildOfClass("PointLight")
	end

	-- the casting hand: its emitters move onto the character, the beams run from the hand to the tip
	local handRig = VFX.rig("IceHand")
	local handPart = character:FindFirstChild("LeftHand") or character:FindFirstChild("Left Arm") or character:FindFirstChild("HumanoidRootPart")
	if handRig and handPart and handPart:IsA("BasePart") then
		local att = handRig:FindFirstChild("Hand")
		if att and att:IsA("Attachment") then
			att.Name = "IceSlideHand"
			att.Position = Vector3.new(0, -handPart.Size.Y * 0.5, 0)
			att.Parent = handPart
			self.handAtt = att
			VFX.streams(att, self.streams)
			local tip = head and head:FindFirstChild("Tip")
			if head and tip and tip:IsA("Attachment") then
				for _, b in handRig:GetChildren() do
					if b:IsA("Beam") then
						b.Attachment0 = att
						b.Attachment1 = tip
						b.Enabled = true
						b.Parent = head
						table.insert(self.beams, b)
					end
				end
			end
		end
	end
	if handRig then
		handRig:Destroy()
	end

	local feet = self.feet
	self.rush = feet and Sfx.loop("Rush", feet) or nil
	self.roar = feet and Sfx.loop("Roar", feet) or nil
	self.crackle = head and Sfx.loop("Crackle", head) or nil
	return self
end

export type SlideFX = typeof(SlideFX.new(Instance.new("Model")))

--[[ Every frame while on the ice.
	headCF: the tip (looking the way it goes). feetCF: the slide under the rider (looking along it).
	lean -1..1: side force (+ = turning right). energy 0..1: boost. riding: the tip is still growing. ]]
function SlideFX.update(self: SlideFX, dt: number, headCF: CFrame, feetCF: CFrame, speed: number, lean: number, energy: number, riding: boolean)
	if not self.alive then
		return
	end
	local head, feet, trail = self.head, self.feet, self.trail
	if head then
		head.CFrame = headCF
	end
	if feet then
		feet.CFrame = feetCF
	end
	if trail then
		trail.CFrame = headCF * CFrame.new(0, -0.2, TRAIL_BEHIND)
	end
	local tip = (riding and self.tipOn) and 1 or 0
	local moved = 0
	local last = self.lastHead
	if last and tip > 0 then
		moved = math.min((headCF.Position - last).Magnitude, 6)
		if speed > 80 then
			moved *= 80 / speed -- a boost does not get to pour out more particles per second
		end
	end
	self.lastHead = headCF.Position

	local carve = math.clamp((math.abs(lean) - 0.22) / 0.6, 0, 1)
	local drive = {
		tip = tip,
		ride = 1,
		speed = math.clamp((speed - 25) / 60, 0, 1.4),
		boost = energy,
		carveL = lean > 0 and carve or 0, -- turning right throws the spray out to the left
		carveR = lean < 0 and carve or 0,
	}
	for _, s in self.streams do
		if s.perStud > 0 then
			VFX.feed(s, s.perStud * moved)
		else
			local k = (drive :: any)[s.drive] or 0
			if k > 0 then
				VFX.feed(s, s.perSecond * k * dt)
			end
		end
	end

	local light = self.light
	if light then
		local base = light:GetAttribute("Brightness") or 1.5
		local boost = light:GetAttribute("BoostBrightness") or 2.6
		local want = tip * (base + (boost - base) * energy)
		if math.abs(want - self.lastLight) > 0.05 then
			self.lastLight = want
			light.Brightness = want
		end
	end

	heat = energy
	local rush, roar, crackle = self.rush, self.roar, self.crackle
	local k = math.clamp((speed - 12) / 75, 0, 1.25)
	if rush then
		-- the rush swells and rises in pitch with speed, and leans a little louder in a hard turn
		rush.Volume = Sfx.LOOPS.Rush.volume * (k ^ 1.4) * (1 + 0.25 * math.abs(lean)) * Sfx.Volume
		rush.PlaybackSpeed = 0.72 + 0.62 * math.clamp(speed / 110, 0, 1.2)
	end
	if roar then
		roar.Volume = Sfx.LOOPS.Roar.volume * energy * Sfx.Volume
	end
	if crackle then
		crackle.Volume = Sfx.LOOPS.Crackle.volume * tip * (0.6 + 0.4 * k) * Sfx.Volume
		crackle.PlaybackSpeed = 1.1 + 0.25 * energy
	end
	if math.abs(lean) > 0.62 and math.abs(self.lastLean) <= 0.62 then
		Sfx.play("Carve", feetCF.Position)
	end
	self.lastLean = lean
end

-- A one-shot effect with its sound (IceStart, IceCatch, IceBoost, IceStop, IceLeap, IceLand).
function SlideFX.burst(self: SlideFX?, name: string, cf: CFrame)
	VFX.play(name, cf)
	local sound = BURST_SOUND[name]
	if sound then
		Sfx.play(sound, cf.Position)
	end
end

-- The tip has stopped for good: no more ice is being made.
function SlideFX.tipDone(self: SlideFX)
	self.tipOn = false
	for _, b in self.beams do
		b.Enabled = false
	end
end

-- Frost ribbons on hands and feet for a moment (the leap).
function SlideFX.leapTrails(character: Model, seconds: number)
	local template = game:GetService("ReplicatedStorage"):FindFirstChild("VFX")
	local source = template and template:FindFirstChild("IceLeapTrail")
	local trail = source and source:FindFirstChildOfClass("Trail")
	if not trail then
		return
	end
	local made: { Instance } = {}
	for _, name in { "LeftHand", "RightHand", "LeftFoot", "RightFoot" } do
		local part = character:FindFirstChild(name)
		if part and part:IsA("BasePart") then
			local a0 = Instance.new("Attachment")
			a0.Position = Vector3.new(0, 0, -part.Size.Z * 0.5)
			a0.Parent = part
			local a1 = Instance.new("Attachment")
			a1.Position = Vector3.new(0, 0, part.Size.Z * 0.5)
			a1.Parent = part
			local t = trail:Clone()
			t.Attachment0 = a0
			t.Attachment1 = a1
			t.Enabled = true
			t.Parent = part
			table.insert(made, t)
			table.insert(made, a0)
			table.insert(made, a1)
		end
	end
	task.delay(seconds, function()
		for _, inst in made do
			if inst:IsA("Trail") then
				inst.Enabled = false
			end
		end
		task.delay(0.5, function()
			for _, inst in made do
				inst:Destroy()
			end
		end)
	end)
end

-- The ride is over: stop making particles, let the ones in the air finish, fade the sound.
function SlideFX.finish(self: SlideFX, mode: string)
	if not self.alive then
		return
	end
	self.alive = false
	for _, b in self.beams do
		b.Enabled = false
	end
	if self.light then
		self.light.Brightness = 0
	end
	for _, sound in { self.rush, self.roar, self.crackle } do
		if sound then
			TweenService:Create(sound, TweenInfo.new(0.45), { Volume = 0 }):Play()
		end
	end
	local head, feet, trail, hand = self.head, self.feet, self.trail, self.handAtt
	task.delay(2.6, function()
		for _, inst in { head, feet, trail, hand } :: { Instance? } do
			if inst then
				inst:Destroy()
			end
		end
	end)
end

return SlideFX
