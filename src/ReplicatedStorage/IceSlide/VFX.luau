--!strict
--[[
	VFX (client): plays the effect templates kept in ReplicatedStorage.VFX. The templates are plain
	instances made in Edit mode, so every size, colour, count and delay can be tuned in Studio
	without touching code. Particles only; the emitters sit at Rate 0 and are fired from here.

	Three kinds of template, told apart by their attributes:
		burst   EmitCount + EmitDelay on each emitter      VFX.play(name, cframe)
		stamp   EmitCount only, fired many times a second  VFX.stamp(name, cframe)
		stream  PerSecond + Drive, or PerStud              VFX.rig(name) + VFX.streams(rig)
]]
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local VFX = {}

export type Stream = {
	emitter: ParticleEmitter,
	perSecond: number,
	perStud: number,
	drive: string,
	acc: number,
}

local STAMP_COPIES = 6

local templates: Instance? = nil
local holder: Folder? = nil
local stamps: { [string]: { copies: { BasePart }, emitters: { { ParticleEmitter } }, counts: { { number } }, nextIndex: number } } = {}

local function source(): Instance?
	if not templates then
		templates = ReplicatedStorage:WaitForChild("VFX", 10)
	end
	return templates
end

-- The folder in the world that holds every running effect.
function VFX.world(): Folder
	local h = holder
	if not h or not h.Parent then
		local f = Instance.new("Folder")
		f.Name = "IceSlideFX"
		f.Archivable = false
		f.Parent = Workspace
		holder = f
		h = f
	end
	return h :: Folder
end

-- One-shot effect: every emitter fires its EmitCount after its EmitDelay, lights flash and fade.
function VFX.play(name: string, cf: CFrame)
	local src = source()
	local template = src and src:FindFirstChild(name)
	if not template or not template:IsA("BasePart") then
		return
	end
	local clone = template:Clone()
	clone.CFrame = cf
	clone.Parent = VFX.world()
	local longest = 0
	for _, d in clone:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local count = d:GetAttribute("EmitCount") or 0
			local delay = d:GetAttribute("EmitDelay") or 0
			longest = math.max(longest, delay + d.Lifetime.Max)
			-- a fresh clone needs a frame in the world before it can emit
			task.delay(math.max(delay, 0.02), function()
				if d.Parent then
					d:Emit(count)
				end
			end)
		elseif d:IsA("PointLight") then
			local peak = d:GetAttribute("PeakBrightness") or 0
			local delay = d:GetAttribute("EmitDelay") or 0
			local fade = d:GetAttribute("FadeTime") or 0.4
			longest = math.max(longest, delay + fade)
			task.delay(delay, function()
				if d.Parent then
					d.Brightness = peak
					TweenService:Create(d, TweenInfo.new(fade, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Brightness = 0 }):Play()
				end
			end)
		end
	end
	task.delay(longest + 0.3, function()
		clone:Destroy()
	end)
end

-- Small effect that fires at once from one of a few shared copies (no cloning per use).
function VFX.stamp(name: string, cf: CFrame)
	local set = stamps[name]
	if not set then
		local src = source()
		local template = src and src:FindFirstChild(name)
		if not template or not template:IsA("BasePart") then
			return
		end
		set = { copies = {}, emitters = {}, counts = {}, nextIndex = 1 }
		for i = 1, STAMP_COPIES do
			local clone = template:Clone()
			clone.Parent = VFX.world()
			local list, counts = {}, {}
			for _, d in clone:GetDescendants() do
				if d:IsA("ParticleEmitter") then
					table.insert(list, d)
					table.insert(counts, d:GetAttribute("EmitCount") or 1)
				end
			end
			set.copies[i] = clone
			set.emitters[i] = list
			set.counts[i] = counts
		end
		stamps[name] = set
	end
	local i = set.nextIndex
	set.nextIndex = i % STAMP_COPIES + 1
	local part = set.copies[i]
	if not part.Parent then
		stamps[name] = nil -- the world folder was cleared; rebuild next time
		return
	end
	part.CFrame = cf
	local counts = set.counts[i]
	for k, emitter in set.emitters[i] do
		emitter:Emit(counts[k])
	end
end

-- A copy of a stream template, placed in the world. The caller moves it and drives its streams.
function VFX.rig(name: string): Instance?
	local src = source()
	local template = src and src:FindFirstChild(name)
	if not template then
		return nil
	end
	local clone = template:Clone()
	clone.Parent = VFX.world()
	return clone
end

-- The stream emitters inside something, with their rates.
function VFX.streams(inst: Instance, into: { Stream }?): { Stream }
	local list = into or {}
	for _, d in inst:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local perSecond = d:GetAttribute("PerSecond")
			local perStud = d:GetAttribute("PerStud")
			if perSecond or perStud then
				table.insert(list, {
					emitter = d,
					perSecond = perSecond or 0,
					perStud = perStud or 0,
					drive = d:GetAttribute("Drive") or "ride",
					acc = 0,
				})
			end
		end
	end
	return list
end

-- Fires a stream for this frame. amount = particles wanted (may be a fraction; it is carried over).
function VFX.feed(stream: Stream, amount: number)
	local acc = stream.acc + amount
	if acc >= 1 then
		local n = math.floor(acc)
		acc -= n
		stream.emitter:Emit(n)
	end
	stream.acc = acc
end

return VFX
