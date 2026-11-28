--!strict
--[[
	Pose: the riding stance, solved every frame from the real motion (no animation asset).

	The rider balances on planted feet. What the body "feels" is gravity plus its own acceleration,
	so it leans into a turn, back under braking and forward when it speeds up or climbs, exactly as
	hard as the motion asks. The whole body pivots about the feet (two-bone IK per leg keeps both
	soles flat on the ice and fits any R15 proportions). Parts follow at different speeds: the hips
	answer first, the chest a beat later, the rear arm last and with a little swing. The eyes and
	the lead hand go for the ice tip, so the head turns into a bend before the body gets there.

	Works with Motor6D joints and with AnimationConstraint joints. R15 only; on anything else
	Pose.new returns nil and the character keeps its own animation.

	Joint maths: Part1.CFrame = Part0.CFrame * C0 * Transform * C1:Inverse().
	With the usual unrotated C0/C1: +X swings a hanging limb forward, +Y turns left, +Z rolls left.
]]
local Config = require(script.Parent.Config)

local P = Config.Pose

local Pose = {}
Pose.__index = Pose

type Joint = {
	inst: any, -- Motor6D or AnimationConstraint
	part0: BasePart,
	part1: BasePart,
	c0: CFrame,
	c1: CFrame,
}

export type Signals = {
	side: number, -- radians the balance line leans to the right of the slide's own up
	fore: number, -- radians it leans forward
	twist: number, -- radians the shoulders open to the left (towards a coming turn)
	load: number, -- extra weight on the legs, about -1 .. 1.4
	energy: number, -- 0..1 boosting
	reach: Vector3?, -- world point the lead hand and the eyes go for (the ice tip)
}

local NEEDED = {
	"LowerTorso", "UpperTorso", "Head",
	"LeftUpperArm", "LeftLowerArm", "LeftHand", "RightUpperArm", "RightLowerArm", "RightHand",
	"LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot",
}

-- Joints of a character, keyed by the name of the part each one moves.
local function collect(character: Model): { [string]: Joint }?
	local joints: { [string]: Joint } = {}
	for _, d in character:GetDescendants() do
		if d:IsA("Motor6D") then
			local p0, p1 = d.Part0, d.Part1
			if p0 and p1 and d.Enabled then
				joints[p1.Name] = { inst = d, part0 = p0, part1 = p1, c0 = d.C0, c1 = d.C1 }
			end
		elseif d:IsA("AnimationConstraint") then
			local a0, a1 = d.Attachment0, d.Attachment1
			if a0 and a1 and d.Enabled then
				local p0, p1 = a0.Parent, a1.Parent
				if p0 and p1 and p0:IsA("BasePart") and p1:IsA("BasePart") and not joints[p1.Name] then
					joints[p1.Name] = { inst = d, part0 = p0, part1 = p1, c0 = a0.CFrame, c1 = a1.CFrame }
				end
			end
		end
	end
	for _, name in NEEDED do
		if not joints[name] then
			return nil
		end
	end
	return joints
end

function Pose.new(character: Model)
	local joints = collect(character)
	if not joints then
		return nil
	end
	local self = setmetatable({}, Pose)
	self.character = character
	self.joints = joints
	local function legLengths(side: string): { number }
		local hip, knee, ankle = joints[side .. "UpperLeg"], joints[side .. "LowerLeg"], joints[side .. "Foot"]
		local upper = (knee.c0.Position - hip.c1.Position).Magnitude
		local lower = (ankle.c0.Position - knee.c1.Position).Magnitude
		local sole = ankle.c1.Position.Y + ankle.part1.Size.Y * 0.5
		return { upper, lower, sole }
	end
	self.leftLeg = legLengths("Left")
	self.rightLeg = legLengths("Right")
	-- the stance numbers in Config are for a leg 2 studs long; other bodies scale them
	self.scale = (self.leftLeg[1] + self.leftLeg[2] + self.leftLeg[3]) / 2
	self.castHand = joints.LeftHand.part1
	-- springs: { value, speed }
	self.sHipSide = { 0, 0 }
	self.sHipFore = { 0, 0 }
	self.sChestSide = { 0, 0 }
	self.sChestFore = { 0, 0 }
	self.sArmSide = { 0, 0 }
	self.sArmFore = { 0, 0 }
	self.sTwist = { 0, 0 }
	self.sCrouch = { P.Crouch * 0.5, 0 }
	self.sHeadYaw = { 0, 0 }
	self.sHeadPitch = { 0, 0 }
	self.kickAt = -10
	self.kickSize = 0
	self.leapAt = -10
	self.leapFrom = nil :: { [string]: CFrame }?
	self.lastSoleError = 0
	return self
end

export type Pose = typeof(assert(Pose.new(Instance.new("Model"))))

-- Damped spring step. omega = how fast, zeta = 1 no overshoot, lower = swings past and settles.
local function spring(s: { number }, target: number, omega: number, zeta: number, dt: number): number
	local steps = dt > 1 / 45 and 2 or 1
	local h = dt / steps
	local p, v = s[1], s[2]
	for _ = 1, steps do
		v += ((target - p) * omega * omega - 2 * zeta * omega * v) * h
		p += v * h
	end
	s[1], s[2] = p, v
	return p
end

--[[ The balance line of a rider, from the real motion.
	accel: acceleration of the body (world). sideForce: the part of it across the slide (+ right).
	tipTurn: how fast the ice tip is turning about the slide's up (radians/second, + left).
	Returns side, fore, twist in radians, ready for Signals. ]]
function Pose.balance(rideCF: CFrame, accel: Vector3, tipTurn: number): (number, number, number)
	local up, right, look = rideCF.UpVector, rideCF.RightVector, rideCF.LookVector
	local feel = accel + Vector3.yAxis * P.BalanceGravity
	local y = math.max(feel:Dot(up), 1)
	local side = math.atan2(feel:Dot(right), y)
	local fore = math.atan2(feel:Dot(look), y) * P.ForeShare
	side += math.rad(P.CarveLean) * math.clamp(accel:Dot(right) / P.SideForceFull, -1, 1)
	side -= math.rad(P.AheadLean) * math.clamp(tipTurn, -2, 2)
	local maxSide, maxFore = math.rad(P.MaxSide), math.rad(P.MaxFore)
	return math.clamp(side, -maxSide, maxSide), math.clamp(fore, -maxFore, maxFore), math.clamp(tipTurn * P.AheadTwist, -0.5, 0.5)
end

-- A quick dip of the knees (push off, boost).
function Pose.kick(self: Pose, t: number, size: number)
	self.kickAt = t
	self.kickSize = size
end

-- Rotation that swings a hanging limb (pointing down its own -Y) to point along dirWorld.
local function aim(jointFrame: CFrame, dirWorld: Vector3): CFrame
	local dj = jointFrame:VectorToObjectSpace(dirWorld).Unit
	local from = -Vector3.yAxis
	local axis = from:Cross(dj)
	local s = axis.Magnitude
	local c = from:Dot(dj)
	if s < 1e-5 then
		return c > 0 and CFrame.identity or CFrame.Angles(math.pi, 0, 0)
	end
	return CFrame.fromAxisAngle(axis / s, math.atan2(s, c))
end

--[[ Two-bone leg. sole: where the middle of the sole goes (world). footRot: rotation of the foot
	(world). pole: where the knee points. Returns the three joint transforms and where the sole lands. ]]
local function solveLeg(
	joints: { [string]: Joint }, side: string, lengths: { number }, lowerTorso: CFrame,
	sole: Vector3, footRot: CFrame, pole: Vector3, surfaceUp: Vector3
): (CFrame, CFrame, CFrame, Vector3)
	local hip, knee, ankle = joints[side .. "UpperLeg"], joints[side .. "LowerLeg"], joints[side .. "Foot"]
	local upper, lower, soleDrop = lengths[1], lengths[2], lengths[3]
	local hipFrame = lowerTorso * hip.c0
	local h = hipFrame.Position
	local anklePos = sole + surfaceUp * soleDrop
	local toAnkle = anklePos - h
	local reach = math.clamp(toAnkle.Magnitude, math.abs(upper - lower) + 0.02, upper + lower - 0.02)
	local dir = toAnkle.Unit
	anklePos = h + dir * reach
	local cosA = (upper * upper + reach * reach - lower * lower) / (2 * upper * reach)
	local sinA = math.sqrt(math.max(0, 1 - cosA * cosA))
	local poleFlat = pole - dir * pole:Dot(dir)
	poleFlat = poleFlat.Magnitude > 1e-3 and poleFlat.Unit or lowerTorso.LookVector
	local kneePos = h + dir * (upper * cosA) + poleFlat * (upper * sinA)
	local legRight = dir:Cross(poleFlat).Unit

	local f1 = CFrame.fromMatrix(h, legRight, (h - kneePos).Unit)
	local tHip = hipFrame:ToObjectSpace(f1)
	local upperCF = f1 * hip.c1:Inverse()

	local kneeFrame = upperCF * knee.c0
	local k = kneeFrame.Position
	local f2 = CFrame.fromMatrix(k, legRight, (k - anklePos).Unit)
	local tKnee = kneeFrame:ToObjectSpace(f2)
	local lowerCF = f2 * knee.c1:Inverse()

	local ankleFrame = lowerCF * ankle.c0
	local f3 = footRot.Rotation + ankleFrame.Position
	local tAnkle = ankleFrame:ToObjectSpace(f3)
	local solePos = (f3 * ankle.c1:Inverse()) * Vector3.new(0, -ankle.part1.Size.Y * 0.5, 0)
	return tHip, tKnee, tAnkle, solePos
end

--[[ Writes the stance.
	rideCF: where the root part rides (looking along the slide, up = the slide's up).
	rideHeight: distance from the root part's centre down to the ice.
	weight 0..1 blends from whatever animation is playing. ]]
function Pose.apply(self: Pose, rideCF: CFrame, rideHeight: number, weight: number, sig: Signals, dt: number, t: number)
	if weight <= 0 then
		return
	end
	local J = self.joints
	local e = sig.energy
	local up, look, right = rideCF.UpVector, rideCF.LookVector, rideCF.RightVector

	-- follow-through: hips first, chest a beat later, rear arm last and with a little swing
	local hipSide = spring(self.sHipSide, sig.side, 11, 0.85, dt)
	local hipFore = spring(self.sHipFore, sig.fore, 10, 0.85, dt)
	local chestSide = spring(self.sChestSide, sig.side, 6.5, 0.7, dt)
	local chestFore = spring(self.sChestFore, sig.fore, 6.5, 0.7, dt)
	local armSide = spring(self.sArmSide, sig.side, 5.5, 0.42, dt)
	local armFore = spring(self.sArmFore, sig.fore, 5.5, 0.42, dt)
	local twist = spring(self.sTwist, sig.twist, 9, 0.8, dt)
	local kick = self.kickSize * math.exp(-math.max(t - self.kickAt, 0) / 0.16)
	local scale = self.scale
	local crouchTarget = (P.Crouch + (P.BoostCrouch - P.Crouch) * e + sig.load * P.LoadCrouch + kick) * scale
	local crouch = math.clamp(spring(self.sCrouch, crouchTarget, 12, 0.7, dt), 0.15 * scale, 1.3 * scale)

	local stance = math.rad(P.StanceYaw)
	local fold = math.rad(P.LeanForward) * (1 + 0.35 * e) + kick * 0.25
	local breath = math.sin(t * 4.3) * 0.02

	-- hips: the body pivots about the feet, so a lean also carries the hips over to that side
	local hipHeight = math.max(2 * scale - crouch, 0.6)
	local tRoot = CFrame.new(
			math.sin(hipSide) * hipHeight * 0.85,
			-(crouch + breath) - hipHeight * (1 - math.cos(hipSide)) * 0.6,
			-math.sin(hipFore) * hipHeight * 0.8
		)
		* CFrame.Angles(-hipFore * 0.6, 0, 0)
		* CFrame.Angles(0, 0, -hipSide * 0.7)
		* CFrame.Angles(0, -stance + twist * 0.4, 0)
		* CFrame.Angles(-fold * 0.45, 0, 0)
	local lowerTorso = rideCF * J.LowerTorso.c0 * tRoot * J.LowerTorso.c1:Inverse()

	-- where the soles stand: lead (left) foot ahead, rear (right) foot behind
	local surface = rideCF.Position - up * rideHeight
	local leadSole = surface + look * ((P.FootForward + e * 0.15) * scale) - right * (P.FootSide * 0.55 * scale)
	local rearSole = surface - look * ((P.FootBack + e * 0.2) * scale) + right * (P.FootSide * 0.55 * scale)

	-- never ask a leg to reach further than it can: a deep lean sinks the hips instead of lifting a foot
	for _ = 1, 2 do
		local leftHip = (lowerTorso * J.LeftUpperLeg.c0).Position
		local rightHip = (lowerTorso * J.RightUpperLeg.c0).Position
		local short = math.max(
			(leadSole + up * self.leftLeg[3] - leftHip).Magnitude - (self.leftLeg[1] + self.leftLeg[2] - 0.04),
			(rearSole + up * self.rightLeg[3] - rightHip).Magnitude - (self.rightLeg[1] + self.rightLeg[2] - 0.04)
		)
		if short <= 0 then
			break
		end
		tRoot = CFrame.new(0, -short * 1.5, 0) * tRoot
		lowerTorso = rideCF * J.LowerTorso.c0 * tRoot * J.LowerTorso.c1:Inverse()
	end

	-- chest: turned part of the way back to the front, folded forward, finishing the lean late
	-- the chest's own share of the lean arrives late; it is turned into the chest's sideways frame
	local lateFore = chestFore * 0.25 + (chestFore - hipFore) * 0.5
	local lateSide = chestSide * 0.25 + (chestSide - hipSide) * 0.5
	local chestTurn = stance * 0.58 - twist
	local ct, st = math.cos(chestTurn), math.sin(chestTurn)
	local tWaist = CFrame.Angles(0, stance * 0.42 + twist * 0.6, 0)
		* CFrame.Angles(-fold * 0.55 - lateFore * ct - lateSide * st, 0, lateFore * st - lateSide * ct)
	local upperTorso = lowerTorso * J.UpperTorso.c0 * tWaist * J.UpperTorso.c1:Inverse()

	-- head: eyes on the ice tip, kept nearer the horizon than the body
	local neckFrame = upperTorso * J.Head.c0
	local gaze = look
	if sig.reach then
		local to = sig.reach - neckFrame.Position
		if to.Magnitude > 2 then
			gaze = (to.Unit + look * 0.35).Unit
		end
	end
	local gl = neckFrame:VectorToObjectSpace(gaze)
	local headYaw = spring(self.sHeadYaw, math.clamp(math.atan2(-gl.X, -gl.Z), -1.15, 1.15), 10, 0.9, dt)
	local headPitch = spring(self.sHeadPitch, math.clamp(math.asin(math.clamp(gl.Y, -1, 1)), -0.5, 0.75), 10, 0.9, dt)
	local bodyRoll = hipSide * 0.75 + chestSide * 0.3
	local tNeck = CFrame.Angles(0, headYaw, 0) * CFrame.Angles(headPitch, 0, 0) * CFrame.Angles(0, 0, bodyRoll * 0.45)

	-- legs: both soles flat on the ice
	local footRot = CFrame.fromMatrix(Vector3.zero, right, up) * CFrame.Angles(0, -stance * 0.85, 0)
	local poleDir = (footRot.LookVector + look * 0.4).Unit
	local lHip, lKnee, lAnkle, lSole = solveLeg(J, "Left", self.leftLeg, lowerTorso, leadSole, footRot, poleDir, up)
	local rHip, rKnee, rAnkle, rSole = solveLeg(J, "Right", self.rightLeg, lowerTorso, rearSole, footRot, poleDir, up)
	self.lastSoleError = math.max(math.abs((lSole - surface):Dot(up)), math.abs((rSole - surface):Dot(up)))

	-- lead arm: reaches for the ice tip
	local leftShoulder = upperTorso * J.LeftUpperArm.c0
	local reachDir = look
	if sig.reach then
		local to = sig.reach - leftShoulder.Position
		if to.Magnitude > 1 then
			reachDir = to.Unit
		end
	end
	local aimDir = (look + reachDir * 1.3 - up * 0.8 - right * 0.12 + up * (math.sin(t * 5.7) * 0.015)).Unit
	local tLeftShoulder = aim(leftShoulder, aimDir)
	local tLeftElbow = CFrame.Angles(math.rad(10 + 8 * e), 0, 0)
	local tLeftWrist = CFrame.Angles(math.rad(-18), 0, 0)

	-- rear arm: out for balance. It drops towards the ice on the inside of a right turn, lifts on
	-- the outside of a left one, is left behind when speeding up and swings forward under braking.
	local rightShoulder = upperTorso * J.RightUpperArm.c0
	local out = math.max(0.75 - 0.35 * e + math.max(0, -armSide) * 0.5, 0.15)
	local down = math.clamp(0.45 - 0.25 * e + armSide * 0.8, -0.35, 1.2)
	local back = 0.9 + 0.6 * e + armFore * 1.2
	local tRightShoulder = aim(rightShoulder, (right * out - up * down - look * back).Unit)
	local tRightElbow = CFrame.Angles(math.rad(26 - 14 * e), 0, 0)

	local function write(name: string, target: CFrame)
		local inst = J[name].inst
		if weight >= 1 then
			inst.Transform = target
		else
			inst.Transform = (inst.Transform :: CFrame):Lerp(target, weight)
		end
	end
	write("LowerTorso", tRoot)
	write("UpperTorso", tWaist)
	write("Head", tNeck)
	write("LeftUpperLeg", lHip)
	write("LeftLowerLeg", lKnee)
	write("LeftFoot", lAnkle)
	write("RightUpperLeg", rHip)
	write("RightLowerLeg", rKnee)
	write("RightFoot", rAnkle)
	write("LeftUpperArm", tLeftShoulder)
	write("LeftLowerArm", tLeftElbow)
	write("LeftHand", tLeftWrist)
	write("RightUpperArm", tRightShoulder)
	write("RightLowerArm", tRightElbow)
	write("RightHand", CFrame.identity)
end

---------------------------------------------------------------------------------------------------
-- the leap off the ice: push off, tucked front flip, open into a spread fall

-- joint angles in radians { x, y, z }. +x swings a limb forward (knees bend with -x), +z lifts it to the body's right
local REACH: { [string]: { number } } = { -- the push: body long, arms thrown up
	UpperTorso = { 0.15, 0, 0 }, Head = { 0.2, 0, 0 },
	LeftUpperArm = { 2.5, 0, -0.25 }, RightUpperArm = { 2.5, 0, 0.25 }, LeftLowerArm = { 0.2, 0, 0 }, RightLowerArm = { 0.2, 0, 0 },
	LeftUpperLeg = { -0.2, 0, 0 }, RightUpperLeg = { -0.1, 0, 0 }, LeftLowerLeg = { -0.2, 0, 0 }, RightLowerLeg = { -0.25, 0, 0 },
	LeftFoot = { -0.35, 0, 0 }, RightFoot = { -0.35, 0, 0 },
}
local TUCK: { [string]: { number } } = { -- the flip: knees to the chest, arms holding them
	UpperTorso = { -0.6, 0, 0 }, Head = { -0.3, 0, 0 },
	LeftUpperArm = { 1.05, 0, 0.2 }, RightUpperArm = { 1.05, 0, -0.2 }, LeftLowerArm = { 1.25, 0, 0 }, RightLowerArm = { 1.25, 0, 0 },
	LeftUpperLeg = { 1.9, 0, 0 }, RightUpperLeg = { 1.75, 0, 0 }, LeftLowerLeg = { -2.05, 0, 0 }, RightLowerLeg = { -1.9, 0, 0 },
	LeftFoot = { 0.2, 0, 0 }, RightFoot = { 0.2, 0, 0 },
}
local OPEN: { [string]: { number } } = { -- the fall: chest out, arms wide, one knee up
	UpperTorso = { 0.22, 0, 0 }, Head = { 0.25, 0, 0 },
	LeftUpperArm = { -0.25, 0, -1.85 }, RightUpperArm = { -0.25, 0, 1.7 }, LeftLowerArm = { 0.55, 0, 0 }, RightLowerArm = { 0.45, 0, 0 },
	LeftUpperLeg = { 0.75, 0, -0.12 }, RightUpperLeg = { -0.25, 0, 0.12 }, LeftLowerLeg = { -1.15, 0, 0 }, RightLowerLeg = { -0.45, 0, 0 },
	LeftFoot = { -0.2, 0, 0 }, RightFoot = { -0.3, 0, 0 },
}
local ZERO3 = { 0, 0, 0 }
Pose.LeapFlipStart = 0.08
Pose.LeapFlipTime = 0.5

-- Remembers the stance the leap starts from.
function Pose.leapStart(self: Pose, t: number)
	self.leapAt = t
	local from: { [string]: CFrame } = {}
	for _, name in NEEDED do
		from[name] = self.joints[name].inst.Transform
	end
	self.leapFrom = from
end

--[[ Writes the leap. Returns how far through the flip it is (0..1), for effects.
	The body turns a full forward circle about the hips while the root part itself stays upright,
	so the Humanoid keeps flying normally underneath. ]]
function Pose.applyLeap(self: Pose, weight: number, t: number): number
	local from = self.leapFrom
	if weight <= 0 or not from then
		return 1
	end
	local e = t - self.leapAt
	local pop = math.clamp(e / 0.1, 0, 1)
	local u = math.clamp((e - Pose.LeapFlipStart) / Pose.LeapFlipTime, 0, 1)
	local flip = u * u * (3 - 2 * u) * math.pi * 2
	local tuck = math.sin(u * math.pi) ^ 0.7
	local open = math.clamp((e - 0.48) / 0.22, 0, 1)
	open = open * open * (3 - 2 * open)
	local flutter = e > 0.7 and math.sin(t * 9) * 0.07 or 0
	local J = self.joints
	for _, name in NEEDED do
		local a, b, c = REACH[name] or ZERO3, TUCK[name] or ZERO3, OPEN[name] or ZERO3
		local x = (a[1] + (c[1] - a[1]) * open) * (1 - tuck) + b[1] * tuck
		local y = (a[2] + (c[2] - a[2]) * open) * (1 - tuck) + b[2] * tuck
		local z = (a[3] + (c[3] - a[3]) * open) * (1 - tuck) + b[3] * tuck
		if name == "LeftUpperArm" then
			z -= flutter
		elseif name == "RightUpperArm" then
			z += flutter
		end
		local target = CFrame.Angles(x, y, z)
		if name == "LowerTorso" then
			target = CFrame.Angles(-flip, 0, 0) * target
		end
		if pop < 1 then
			target = from[name]:Lerp(target, pop)
		end
		local inst = J[name].inst
		if weight >= 1 then
			inst.Transform = target
		else
			inst.Transform = (inst.Transform :: CFrame):Lerp(target, weight)
		end
	end
	return u
end

return Pose
