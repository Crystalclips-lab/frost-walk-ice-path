--!strict
--[[
	Ribbon (client only): one ice slide in the world.

	It is fed cross-sections ("rings") a fixed distance apart. It grows each one in behind the tip,
	lets fresh ice clear from white to blue, hangs icicles, pops rim crystals, lays an invisible
	floor to walk on, then frosts over and crumbles each ring when it gets old. The same class draws
	the local player's slide and every other player's (those are fed from the network), and because
	all its randomness comes from the seed, every player sees the same icicles.

	Rings are numbered from 1. Ring g sits (g - 1) * Segment studs along the slide.
]]
local Workspace = game:GetService("Workspace")

local Config = require(script.Parent.Config)
local IceMesh = require(script.Parent.IceMesh)

local ICE = Config.Ice
local SEG = ICE.Segment
local SEGMENTS = IceMesh.SEGMENTS
local CROWN_RESERVE = ICE.CrownSpikes
local DOWN = -Vector3.yAxis

local Ribbon = {}
Ribbon.__index = Ribbon

export type Hooks = {
	-- a ring starts to crumble
	crumble: ((pos: Vector3, right: Vector3, up: Vector3, tan: Vector3, halfW: number) -> ())?,
	-- an icicle or crystal lets go (kind 1 icicle, 2 crystal, 3 crown)
	spikeFall: ((base: Vector3, axis: Vector3, length: number, radius: number, kind: number) -> ())?,
	-- an icicle or crystal starts to grow (order = its place in a crown, 0 otherwise)
	spikeGrow: ((base: Vector3, kind: number, order: number) -> ())?,
}

type SpikeRec = {
	chunk: number,
	slot: number,
	sp: IceMesh.Spike,
	delay: number,
	t0: number,
	dur: number,
	kind: number,
	growth: number,
	order: number,
	sounded: boolean,
}

---------------------------------------------------------------------------------------------------
-- shared pools

local container: Folder? = nil
local chunkPool: { IceMesh.Chunk } = {}
local totalChunks = 0
local building = false
local refusedAt = -100 -- when the engine last refused another mesh (its memory budget is full)
local floorPool: { Part } = {}
local RETRY_AFTER = 5

function Ribbon.container(): Folder
	local c = container
	if not c or not c.Parent then
		local f = Instance.new("Folder")
		f.Name = "IceSlideWorld"
		f.Archivable = false
		f.Parent = Workspace
		container = f
		c = f
	end
	return c :: Folder
end

local function refill()
	if building or #chunkPool >= ICE.SpareChunks or totalChunks >= ICE.MaxChunks then
		return
	end
	if os.clock() - refusedAt < RETRY_AFTER then
		return
	end
	building = true
	task.spawn(function()
		while #chunkPool < ICE.SpareChunks and totalChunks < ICE.MaxChunks do
			local chunk = IceMesh.build(SEG)
			if not chunk then
				refusedAt = os.clock()
				break
			end
			totalChunks += 1
			local part = chunk.part
			part.Material = ICE.Material
			part.Color = ICE.Color
			part.Transparency = ICE.Transparency
			part.Reflectance = ICE.Reflectance
			part.Parent = Ribbon.container()
			table.insert(chunkPool, chunk)
			task.wait()
		end
		building = false
	end)
end

local function takeChunk(): IceMesh.Chunk?
	local chunk = table.remove(chunkPool)
	refill()
	return chunk
end

local function giveChunk(chunk: IceMesh.Chunk)
	IceMesh.collapse(chunk)
	table.insert(chunkPool, chunk)
end

local function takeFloor(): Part
	local part = table.remove(floorPool)
	if not part then
		part = Instance.new("Part")
		part.Name = "IceFloor"
		part.Anchored = true
		part.CanCollide = true
		part.CanTouch = false
		part.Transparency = 1
		part.CastShadow = false
		part.Material = Enum.Material.Ice
		part.Archivable = false
		part.CustomPhysicalProperties = PhysicalProperties.new(0.9, ICE.FloorFriction, 0, 1, 1)
	end
	return part :: Part
end

-- Builds spare chunks in the background so the first slide does not wait for one.
function Ribbon.prewarm()
	refill()
end

function Ribbon.stats(): (number, number)
	return #chunkPool, totalChunks
end

-- Removes everything this module ever made (used when the client shuts the power down, and by tests).
function Ribbon.clearWorld()
	for _, chunk in chunkPool do
		IceMesh.destroy(chunk)
	end
	table.clear(chunkPool)
	for _, part in floorPool do
		part:Destroy()
	end
	table.clear(floorPool)
	totalChunks = 0
	refusedAt = -100
	IceMesh.reset()
	if container then
		container:Destroy()
		container = nil
	end
end

---------------------------------------------------------------------------------------------------

local function taper(x: number): number
	if x <= 0 then
		return 0
	elseif x >= 1 then
		return 1
	end
	return 1 - (1 - x) ^ 2.4
end

local function smooth(x: number): number
	if x <= 0 then
		return 0
	elseif x >= 1 then
		return 1
	end
	return x * x * (3 - 2 * x)
end

local function outBack(x: number): number
	local c1 = 2.2
	local c3 = c1 + 1
	local y = x - 1
	return 1 + c3 * y * y * y + c1 * y * y
end

function Ribbon.new(seed: number, rayParams: RaycastParams, hooks: Hooks?)
	local self = setmetatable({}, Ribbon)
	self.seed = seed
	self.rayParams = rayParams
	self.hooks = (hooks or {}) :: Hooks
	self.count = 0 -- rings made so far
	self.tail = 1 -- first ring that still exists
	self.final = 0 -- rings up to here are fully grown and cleared
	self.pos = {} :: { Vector3 }
	self.tan = {} :: { Vector3 }
	self.up = {} :: { Vector3 }
	self.right = {} :: { Vector3 }
	self.halfW = {} :: { number }
	self.jitL = {} :: { number }
	self.jitR = {} :: { number }
	self.keel = {} :: { number }
	self.energy = {} :: { number }
	self.born = {} :: { number }
	self.dieAt = {} :: { number }
	self.scale = {} :: { number }
	self.crumbling = {} :: { boolean }
	self.gone = {} :: { boolean }
	self.spikesStarted = {} :: { boolean }
	self.spikesOf = {} :: { [number]: { SpikeRec } }
	self.growing = {} :: { SpikeRec }
	self.floor = {} :: { [number]: Part }
	self.chunks = {} :: { [number]: IceMesh.Chunk }
	self.chunkWanted = {} :: { [number]: boolean }
	self.slotNext = {} :: { [number]: number }
	self.firstChunk = 0
	self.headPos = Vector3.zero
	self.headTan = Vector3.zAxis
	self.headUp = Vector3.yAxis
	self.headDist = 0
	self.headS = 0
	self.headEnergy = 0
	self.frozen = false
	self.tipRing = 0
	self.dead = false
	self.floorsOn = true
	return self
end

export type Ribbon = typeof(Ribbon.new(0, RaycastParams.new()))

---------------------------------------------------------------------------------------------------
-- mesh writing

function Ribbon._chunk(self: Ribbon, c: number, now: number): IceMesh.Chunk?
	local chunk = self.chunks[c]
	if chunk then
		return chunk
	end
	if not self.chunkWanted[c] then
		return nil
	end
	chunk = takeChunk()
	if not chunk then
		if totalChunks >= ICE.MaxChunks or os.clock() - refusedAt < RETRY_AFTER then
			self:_hurry(now)
		end
		return nil
	end
	IceMesh.place(chunk, self.pos[c * SEGMENTS + 1])
	self.chunks[c] = chunk
	return chunk
end

-- Out of chunks: the oldest stretch of this slide goes now instead of waiting for its time.
function Ribbon._hurry(self: Ribbon, now: number)
	for g = self.tail, math.min(self.count, self.tail + SEGMENTS) do
		if self.dieAt[g] > now then
			self.dieAt[g] = now + (g - self.tail) * 0.02
		end
	end
end

function Ribbon._writeRing(self: Ribbon, g: number, k: number, frost: number, now: number)
	local c = (g - 1) // SEGMENTS
	local j = (g - 1) - c * SEGMENTS + 1
	local gT = k <= 0 and 0 or k ^ 0.55
	local chunk = self:_chunk(c, now)
	if chunk then
		IceMesh.setRing(chunk, j, self.pos[g], self.right[g], self.up[g], self.halfW[g], k, gT, self.jitL[g], self.jitR[g], self.keel[g])
		IceMesh.setRingFrost(chunk, j, frost)
	end
	if j == 1 and c > 0 then
		local prev = self.chunks[c - 1]
		if prev then
			IceMesh.setRing(prev, SEGMENTS + 1, self.pos[g], self.right[g], self.up[g], self.halfW[g], k, gT, self.jitL[g], self.jitR[g], self.keel[g])
			IceMesh.setRingFrost(prev, SEGMENTS + 1, frost)
		end
	end
end

-- The moving tip: the next ring slot is held as a single point at the head.
function Ribbon._writeTip(self: Ribbon)
	local g = self.count + 1
	local c = (g - 1) // SEGMENTS
	local j = (g - 1) - c * SEGMENTS + 1
	local right = self.headTan:Cross(self.headUp)
	local chunk = self.chunks[c]
	if chunk then
		IceMesh.setRing(chunk, j, self.headPos, right, self.headUp, 1, 0, 0, 0, 0, 1)
	end
	if j == 1 and c > 0 then
		local prev = self.chunks[c - 1]
		if prev then
			IceMesh.setRing(prev, SEGMENTS + 1, self.headPos, right, self.headUp, 1, 0, 0, 0, 0, 1)
		end
	end
end

---------------------------------------------------------------------------------------------------
-- spikes

function Ribbon._takeSlot(self: Ribbon, c: number, crown: boolean): number?
	local n = self.slotNext[c] or 1
	local limit = crown and IceMesh.SPIKES or (IceMesh.SPIKES - CROWN_RESERVE)
	if n > limit then
		return nil
	end
	self.slotNext[c] = n + 1
	return n
end

function Ribbon._addSpike(self: Ribbon, g: number, sp: IceMesh.Spike, kind: number, delay: number, dur: number): SpikeRec?
	local c = (g - 1) // SEGMENTS
	local slot = self:_takeSlot(c, kind == 3)
	if not slot then
		return nil
	end
	local rec: SpikeRec = { chunk = c, slot = slot, sp = sp, delay = delay, t0 = 0, dur = dur, kind = kind, growth = 0, order = 0, sounded = false }
	local list = self.spikesOf[g]
	if not list then
		list = {}
		self.spikesOf[g] = list
	end
	table.insert(list, rec)
	return rec
end

local function makeSpike(base: Vector3, axis: Vector3, length: number, radius: number, mid: number, midRadius: number, bend: Vector3, rng: Random): IceMesh.Spike
	local e1, e2, f1, f2 = IceMesh.spikeFrame(axis, rng:NextNumber(0, 6.283), rng:NextNumber(0.45, 0.95))
	return {
		base = base, axis = axis, e1 = e1, e2 = e2, f1 = f1, f2 = f2,
		length = length, radius = radius, mid = mid, midRadius = midRadius, bend = bend,
	}
end

-- Decides the icicles and crystals of ring g. They start growing once the ring is nearly full width.
function Ribbon._planSpikes(self: Ribbon, g: number, rng: Random)
	local pos, right, up, tan = self.pos[g], self.right[g], self.up[g], self.tan[g]
	local halfW, energy = self.halfW[g], self.energy[g]

	-- share the chunk's slots fairly, so the last rings of a chunk are never left bare
	local c = (g - 1) // SEGMENTS
	local j = (g - 1) - c * SEGMENTS + 1
	local free = IceMesh.SPIKES - CROWN_RESERVE - ((self.slotNext[c] or 1) - 1)
	local allowance = math.ceil(free / (SEGMENTS - j + 1))
	if allowance <= 0 then
		return
	end

	if rng:NextNumber() < ICE.IcicleChance then
		local x0 = rng:NextNumber(-0.62, 0.62)
		local length = ICE.IcicleMin + (ICE.IcicleMax - ICE.IcicleMin) * rng:NextNumber() ^ 2.4
		local depth = 0.74 * self.keel[g] * (1 - 0.45 * math.max(0, (math.abs(x0) - 0.22) / 0.48))
		local base = pos + right * (x0 * halfW) - up * (depth - 0.16)
		local hit = Workspace:Raycast(base, DOWN * (length + 0.8), self.rayParams)
		if hit then
			length = math.min(length, hit.Distance - 0.25)
		end
		if length >= ICE.IcicleMin then
			local axis = (DOWN * 0.9 - up * 0.1 + right * rng:NextNumber(-0.06, 0.06) + tan * rng:NextNumber(-0.06, 0.06)).Unit
			local bend = Vector3.new(rng:NextNumber(-0.12, 0.12), 0, rng:NextNumber(-0.12, 0.12)) * length * 0.35
			local sp = makeSpike(base, axis, length, math.min(0.12 + 0.07 * length, 0.42), rng:NextNumber(0.3, 0.5), rng:NextNumber(0.48, 0.68), bend, rng)
			self:_addSpike(g, sp, 1, rng:NextNumber(0.1, 0.5), ICE.IcicleGrowTime * (0.6 + 0.25 * length))
			allowance -= 1
		end
	end

	local chance = ICE.CrystalChance + (ICE.CrystalBoostChance - ICE.CrystalChance) * energy
	for side = -1, 1, 2 do
		if rng:NextNumber() < chance then
			local roll = rng:NextNumber()
			local n = roll < 0.58 and 1 or (roll < 0.9 and 2 or 3)
			local jit = side < 0 and self.jitL[g] or self.jitR[g]
			local root = pos + right * (side * halfW * 0.9 * (1 + jit * 0.6)) + up * 0.1 + tan * rng:NextNumber(-0.7, 0.7)
			for i = 1, n do
				if allowance <= 0 then
					return
				end
				allowance -= 1
				local length = (ICE.CrystalMin + (ICE.CrystalMax - ICE.CrystalMin) * rng:NextNumber() ^ 2) * (1 + 0.55 * energy) * (i == 1 and 1 or 0.62)
				local axis = (
					right * (side * rng:NextNumber(0.45, 1.0))
					+ up * rng:NextNumber(0.15, 0.85)
					- tan * (rng:NextNumber(0.3, 1.15) * (1 + 0.9 * energy))
				).Unit
				local base = root + right * (side * rng:NextNumber(-0.15, 0.1)) + tan * ((i - 1) * rng:NextNumber(-0.45, 0.45))
				local sp = makeSpike(base, axis, length, 0.15 + 0.075 * length, rng:NextNumber(0.5, 0.72), rng:NextNumber(0.7, 0.96), Vector3.zero, rng)
				self:_addSpike(g, sp, 2, rng:NextNumber(0, 0.12) + (i - 1) * 0.04, ICE.CrystalGrowTime * (0.8 + 0.3 * length))
			end
		end
	end
end

function Ribbon._startSpikes(self: Ribbon, g: number, now: number)
	self.spikesStarted[g] = true
	local list = self.spikesOf[g]
	if list then
		for _, rec in list do
			if rec.t0 == 0 then
				rec.t0 = now + rec.delay
				table.insert(self.growing, rec)
			end
		end
	end
end

--[[ A burst of big crystals attached to ring g.
	"ground": a ring of spikes erupting around a point on the floor.
	"tip": a fan thrown forward off the end of the slide. ]]
function Ribbon.crown(self: Ribbon, g: number, mode: string, at: Vector3, tan: Vector3, up: Vector3, now: number)
	if g < 1 or g > self.count then
		return
	end
	local rng = Random.new(self.seed + g * 104729 + 17)
	local right = tan:Cross(up).Unit
	local n = ICE.CrownSpikes
	for i = 1, n do
		local base: Vector3, axis: Vector3, length: number
		if mode == "ground" then
			local a = (i / n) * 6.283 + rng:NextNumber(-0.25, 0.25)
			local radial = right * math.cos(a) + tan * math.sin(a)
			-- rooted well under the floor, so no leaning crystal shows its open base
			base = at + radial * rng:NextNumber(1.3, 2.4) - up * 0.9
			axis = (radial * rng:NextNumber(0.55, 1.0) + up * rng:NextNumber(0.75, 1.3)).Unit
			length = rng:NextNumber(2.2, 4.3)
		else
			local a = (i / n) * 6.283 + rng:NextNumber(-0.3, 0.3)
			local ringDir = right * math.cos(a) + up * (math.sin(a) * 0.8 + 0.25)
			base = at - tan * rng:NextNumber(0.4, 3.2) + ringDir * 0.15
			axis = (tan * rng:NextNumber(0.7, 1.3) + ringDir * rng:NextNumber(0.35, 0.95)).Unit
			length = rng:NextNumber(1.6, 4.0)
		end
		local sp = makeSpike(base, axis, length, 0.2 + 0.075 * length, rng:NextNumber(0.5, 0.7), rng:NextNumber(0.72, 0.95), Vector3.zero, rng)
		local rec = self:_addSpike(g, sp, 3, 0, 0.16 + 0.03 * length)
		if rec then
			-- evenly spaced, so the crown's notes run up in time
			rec.order = i
			rec.t0 = now + 0.035 * i
			table.insert(self.growing, rec)
		end
	end
end

---------------------------------------------------------------------------------------------------
-- floor

function Ribbon._addFloor(self: Ribbon, g: number)
	local p0, p1 = self.pos[g], self.pos[g + 1]
	local span = p1 - p0
	local length = span.Magnitude
	if length < 0.05 then
		return
	end
	local up = (self.up[g] + self.up[g + 1]).Unit
	local mid = (p0 + p1) * 0.5
	local part = takeFloor()
	part.Size = Vector3.new((self.halfW[g] + self.halfW[g + 1]) * ICE.FloorWidth, 0.6, length + 0.35)
	part.CFrame = CFrame.lookAt(mid, mid + span, up) * CFrame.new(0, -0.3, 0)
	part.Parent = Ribbon.container()
	self.floor[g] = part
end

function Ribbon._dropFloor(self: Ribbon, g: number)
	local part = self.floor[g]
	if part then
		self.floor[g] = nil
		part.Parent = nil
		table.insert(floorPool, part)
	end
end

---------------------------------------------------------------------------------------------------
-- feeding

function Ribbon._commit(self: Ribbon, pos: Vector3, tan: Vector3, up: Vector3, energy: number, now: number)
	local g = self.count + 1
	local right = tan:Cross(up).Unit
	up = right:Cross(tan).Unit
	self.pos[g] = pos
	self.tan[g] = tan
	self.up[g] = up
	self.right[g] = right
	local rng = Random.new(self.seed + g * 7919)
	local wob = ICE.EdgeWobble
	self.jitL[g] = math.noise(g * 0.41, (self.seed % 97) + 0.5) * wob * 1.6 + rng:NextNumber(-0.05, 0.12)
	self.jitR[g] = math.noise(g * 0.41, (self.seed % 89) + 31.5) * wob * 1.6 + rng:NextNumber(-0.05, 0.12)
	self.keel[g] = 1 + math.noise(g * 0.53, (self.seed % 71) + 11.5) * ICE.KeelWobble * 2
	self.halfW[g] = ICE.HalfWidth + (ICE.BoostHalfWidth - ICE.HalfWidth) * energy
	self.energy[g] = energy
	self.born[g] = now
	self.dieAt[g] = now + ICE.Lifetime + rng:NextNumber(-1, 1) * ICE.CrumbleJitter
	self.scale[g] = -1 -- not written yet
	self.crumbling[g] = false
	self.gone[g] = false
	self.count = g
	local c = (g - 1) // SEGMENTS
	self.chunkWanted[c] = true
	if g > 2 then
		self:_planSpikes(g, rng)
	end
end

--[[ Local slide: call every frame with where the tip is. Rings are laid whenever the tip has moved
	a segment further. energy 0..1 (1 = boosting). ]]
function Ribbon.setHead(self: Ribbon, pos: Vector3, tan: Vector3, up: Vector3, energy: number, now: number)
	if self.frozen then
		return
	end
	if self.count == 0 then
		self:_commit(pos, tan, up, energy, now)
	end
	local last = self.count
	local d = (pos - self.pos[last]).Magnitude
	while d >= SEG do
		local a = SEG / d
		self:_commit(self.pos[last]:Lerp(pos, a), self.tan[last]:Lerp(tan, a).Unit, self.up[last]:Lerp(up, a).Unit, energy, now)
		last = self.count
		d = (pos - self.pos[last]).Magnitude
	end
	self.headPos = pos
	self.headTan = tan
	self.headUp = up
	self.headEnergy = energy
	self.headDist = d
	self.headS = (last - 1) * SEG + d
end

-- Network slide: a finished ring arrives. The newest ring is the tip.
function Ribbon.pushRing(self: Ribbon, pos: Vector3, tan: Vector3, up: Vector3, energy: number, now: number)
	if self.frozen then
		return
	end
	self:_commit(pos, tan, up, energy, now)
	self.headPos = pos
	self.headTan = tan
	self.headUp = up
	self.headDist = 0
	self.headS = (self.count - 1) * SEG
end

-- The tip stops here for good. What is left of the growing point becomes the pointed end.
function Ribbon.freeze(self: Ribbon, now: number)
	if self.frozen or self.count == 0 then
		self.frozen = true
		if self.count == 0 then
			self.dead = true
		end
		return
	end
	if self.headDist > 0.05 then
		local s = self.headS
		self:_commit(self.headPos, self.headTan, self.headUp, 0, now)
		self.headS = s
	end
	self.tipRing = self.count
	self.frozen = true
end

---------------------------------------------------------------------------------------------------
-- every frame

function Ribbon.step(self: Ribbon, now: number)
	if self.dead then
		return
	end
	local count = self.count
	local headS = self.headS
	local frozen = self.frozen
	local born, dieAt, scale = self.born, self.dieAt, self.scale
	local frostLead = ICE.FrostTime

	-- chunks that could not be had earlier
	for c = self.firstChunk, (count - 1) // SEGMENTS do
		if self.chunkWanted[c] and not self.chunks[c] then
			if self:_chunk(c, now) then
				local first = c * SEGMENTS + 1
				for g = math.max(first, self.tail), math.min(first + SEGMENTS, count) do
					if not self.gone[g] then
						self:_writeRing(g, math.max(scale[g], 0), g <= self.final and 0 or 1, now)
					end
					local list = self.spikesOf[g]
					if list and (g - 1) // SEGMENTS == c then
						for _, rec in list do
							if rec.growth > 0 then
								IceMesh.setSpike(self.chunks[c], rec.slot, rec.sp, rec.growth)
							end
						end
					end
				end
			end
		end
	end

	-- head side: grow in behind the tip, clear from white to blue
	local contiguous = true
	for g = self.final + 1, count do
		local s = (g - 1) * SEG
		local d = headS - s
		local k = math.min(taper(d / ICE.HeadTaper), taper(s / ICE.TailTaper))
		if g == self.tipRing then
			k = 0
		end
		local age = now - born[g]
		if now < dieAt[g] - frostLead then
			-- fresh ice is white near the tip and clears to blue behind it (or with time, once the tip has stopped)
			local frost = (1 - smooth(d / ICE.FrostLength)) * (1 - smooth(age / ICE.SettleTime))
			if k ~= scale[g] then
				scale[g] = k
				self:_writeRing(g, k, frost, now)
			else
				local c = (g - 1) // SEGMENTS
				local j = (g - 1) - c * SEGMENTS + 1
				local chunk = self.chunks[c]
				if chunk then
					IceMesh.setRingFrost(chunk, j, frost)
				end
				if j == 1 and c > 0 and self.chunks[c - 1] then
					IceMesh.setRingFrost(self.chunks[c - 1], SEGMENTS + 1, frost)
				end
			end
		end
		if k > 0.86 and not self.spikesStarted[g] then
			self:_startSpikes(g, now)
		end
		if self.floorsOn and k > 0.9 and g > 1 and scale[g - 1] > 0.9 and not self.floor[g - 1] and not self.crumbling[g - 1] and not self.crumbling[g] then
			self:_addFloor(g - 1)
		end
		if contiguous and (d >= ICE.HeadTaper or frozen) and (d >= ICE.FrostLength or age >= ICE.SettleTime) then
			self.final = g
		else
			contiguous = false
		end
	end
	if not frozen and count > 0 then
		self:_writeTip()
	end

	-- spikes that are growing
	local growing = self.growing
	local i = 1
	while i <= #growing do
		local rec = growing[i]
		local x = (now - rec.t0) / rec.dur
		local done = false
		if rec.growth < 0 then
			done = true -- its ring crumbled meanwhile
		elseif x > 0 then
			if not rec.sounded then
				rec.sounded = true
				local grow = self.hooks.spikeGrow
				if grow then
					grow(rec.sp.base, rec.kind, rec.order)
				end
			end
			local gr: number
			if x >= 1 then
				gr = 1
				done = true
			elseif rec.kind == 1 then
				local y = 1 - x
				gr = 1 - y * y * y
			else
				gr = outBack(x)
			end
			rec.growth = gr
			local chunk = self.chunks[rec.chunk]
			if chunk then
				IceMesh.setSpike(chunk, rec.slot, rec.sp, gr)
			end
		end
		if done then
			growing[i] = growing[#growing]
			growing[#growing] = nil
		else
			i += 1
		end
	end

	-- tail side: frost over, crumble, vanish
	local margin = frostLead + ICE.CrumbleJitter * 2
	local g = self.tail
	while g <= count do
		local die = dieAt[g]
		if now < die - margin then
			break
		end
		if not self.gone[g] then
			local pre = (now - (die - frostLead)) / frostLead
			if pre > 0 then
				local dz = 1
				if now >= die then
					if not self.crumbling[g] then
						self:_beginCrumble(g)
					end
					local x = (now - die) / ICE.CrumbleTime
					dz = x >= 1 and 0 or 1 - x * x
				end
				self:_writeRing(g, math.max(scale[g], 0) * dz, math.min(pre, 1), now)
				if dz <= 0 then
					self.gone[g] = true
				end
			end
		end
		g += 1
	end
	while self.tail <= count and self.gone[self.tail] do
		self.tail += 1
	end

	-- hand back chunks whose every ring is gone
	while true do
		local c = self.firstChunk
		local lastRing = math.min(count, (c + 1) * SEGMENTS + 1)
		if self.tail > lastRing and (frozen or count > lastRing) then
			local chunk = self.chunks[c]
			if chunk then
				self.chunks[c] = nil
				giveChunk(chunk)
			end
			self.chunkWanted[c] = false
			self.firstChunk = c + 1
			if lastRing >= count then
				break
			end
		else
			break
		end
	end

	if frozen and self.tail > count then
		self:destroy()
	end
end

function Ribbon._beginCrumble(self: Ribbon, g: number)
	self.crumbling[g] = true
	self:_dropFloor(g)
	self:_dropFloor(g - 1)
	local hooks = self.hooks
	local list = self.spikesOf[g]
	if list then
		for _, rec in list do
			local chunk = self.chunks[rec.chunk]
			if rec.growth > 0.3 and hooks.spikeFall then
				hooks.spikeFall(rec.sp.base, rec.sp.axis, rec.sp.length * rec.growth, rec.sp.radius, rec.kind)
			end
			if chunk then
				IceMesh.setSpike(chunk, rec.slot, rec.sp, 0)
			end
			rec.growth = -1
		end
		self.spikesOf[g] = nil
	end
	if hooks.crumble and self.scale[g] > 0.2 then
		hooks.crumble(self.pos[g], self.right[g], self.up[g], self.tan[g], self.halfW[g])
	end
end

---------------------------------------------------------------------------------------------------
-- reading

-- Centre line of the riding surface at distance s along the slide: position, direction, up.
function Ribbon.sample(self: Ribbon, s: number): (Vector3, Vector3, Vector3)
	local count = self.count
	if count < 2 then
		return self.headPos, self.headTan, self.headUp
	end
	local f = s / SEG + 1
	local g = math.clamp(math.floor(f), 1, count - 1)
	local t = math.clamp(f - g, 0, 1)
	local p0, p1 = self.pos[g], self.pos[g + 1]
	local m0, m1 = self.tan[g] * SEG, self.tan[g + 1] * SEG
	local t2 = t * t
	local t3 = t2 * t
	local pos = p0 * (2 * t3 - 3 * t2 + 1) + m0 * (t3 - 2 * t2 + t) + p1 * (-2 * t3 + 3 * t2) + m1 * (t3 - t2)
	local vel = p0 * (6 * t2 - 6 * t) + m0 * (3 * t2 - 4 * t + 1) + p1 * (-6 * t2 + 6 * t) + m1 * (3 * t2 - 2 * t)
	local tan = vel.Magnitude > 1e-4 and vel.Unit or self.tan[g]
	local up = self.up[g]:Lerp(self.up[g + 1], t)
	up = up - tan * up:Dot(tan)
	up = up.Magnitude > 1e-4 and up.Unit or self.up[g]
	return pos, tan, up
end

-- Distance along the slide of the last ring that is wide enough to stand on.
function Ribbon.rideEnd(self: Ribbon): number
	return math.max(self.headS - ICE.HeadTaper - 1, 0)
end

function Ribbon.destroy(self: Ribbon)
	if self.dead then
		return
	end
	self.dead = true
	for c, chunk in self.chunks do
		giveChunk(chunk)
	end
	table.clear(self.chunks)
	for g, part in self.floor do
		part.Parent = nil
		table.insert(floorPool, part)
	end
	table.clear(self.floor)
	table.clear(self.growing)
end

return Ribbon
