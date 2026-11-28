--!strict
--[[
	Sfx (client): the sound of the ice slide. Code asks for a sound by name; recordings, volumes and
	pitches live here so the whole mix can be retuned in one place.

	The set is built to feel rewarding, not only real. Every action stacks three things:
		weight   a low thump (117 Hz)
		motion   a whoosh or a rising hiss
		reward   bright ringing notes from a metal triangle and a glass clink, tuned to one key
		         (C major), plus a bell-tree shimmer
	Notes always climb: start is C-E-G, a boost adds the octave, the crystal crown at a stop runs a
	seven-note arpeggio in time with the crystals, and while boosting each new rim crystal plays the
	next note up the scale.

	Every recording is from Roblox's licensed effects library (uploader ProSoundEffects), checked
	with MarketplaceService:GetProductInfo on 2026-11-20. No music, no user uploads. The start time
	and pitch noted beside each one were measured with an AudioAnalyzer, not guessed.

	Layer fields: rec, vol, speed (number or {low, high}), at = start late (seconds),
	from = where in the recording to start (number or {low, high}), len = cut after this long.

	Mix: the volumes are set from each recording's measured peak loudness (Sound.PlaybackLoudness:
	triangle 128, glass 142-189, thump 144, whoosh 98, rising hiss 79, bell tree 41 / 75, ice crack
	380, skates planted 187, brake scrape 67, rush loops about 110), so that the thump is the
	loudest thing, the notes sit clearly on top and the rushing air stays under them.
]]
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local VFX = require(script.Parent.VFX)

local Sfx = {}

Sfx.Volume = 1 -- master

local REC: { [string]: number } = {
	tri = 9116223900, -- metal triangle: rings at 1,383 Hz, starts at 0.01 s
	tink = 9114596712, -- glass clink: 2,602 Hz, starts at 0.10 s
	clink = 9114597147, -- glass clink: 2,602 Hz, starts at 0.08 s
	shimmer = 9119447936, -- bell tree: first burst from 0.48 s (a quiet recording)
	shimmer2 = 9119448154, -- bell tree: burst from 1.88 s
	thump = 9114079968, -- boomy thump: 117 Hz, starts at 0.07 s
	whoosh = 9120972321, -- quick whoosh: starts at 0.08 s
	rise = 9125805579, -- rising hiss: starts at 0.17 s, peaks at 0.73 s
	crack = 9114858583, -- ice cracking: loud, starts at 0.22 s, biggest crack at 0.53 s
	glass = 9114590269, -- glass breaking: the main hit is at 1.33 s
	plant = 9114812949, -- skates planted on ice: strongest at 1.33 s
	brake = 9114867753, -- skate braking: the scrape itself runs from 2.3 s to 2.9 s
}

local function st(semitones: number): number
	return 2 ^ (semitones / 12)
end

-- The triangle at speed 0.75 is C6. The glass clink at speed 0.5 is E6, so its notes are written
-- as semitones from E6 that land on C major.
local TRI = 0.75
local TINK = 0.5
local ARPEGGIO = { -4, 0, 3, 8, 12, 15, 20 } -- C E G C E G C
local SCALE = { -4, -2, 0, 3, 5, 8, 10, 12, 15, 17, 20 } -- C D E G A, two octaves

type Layer = { rec: string, vol: number, speed: any, at: number?, from: any, len: number? }

local SOUNDS: { [string]: { layers: { Layer }, minGap: number? } } = {
	-- the slide bursts out of the ground: thump, crack, rising hiss, then C-E-G and a shimmer
	Start = { layers = {
		{ rec = "thump", vol = 0.95, speed = 1.0, from = 0.05, len = 1.2 },
		{ rec = "crack", vol = 0.2, speed = 1.3, from = 0.2, len = 0.7 },
		{ rec = "rise", vol = 0.5, speed = 1.15, from = 0.15, len = 0.9 },
		{ rec = "tri", vol = 0.36, speed = TRI * st(0), at = 0.06, len = 0.5 },
		{ rec = "tri", vol = 0.42, speed = TRI * st(4), at = 0.13, len = 0.5 },
		{ rec = "tri", vol = 0.52, speed = TRI * st(7), at = 0.2, len = 1.3 },
		{ rec = "shimmer", vol = 1.6, speed = 1.0, at = 0.1, from = 0.5, len = 1.5 },
	} },
	-- the ice catches a falling rider: whoosh, G then the high C
	Catch = { layers = {
		{ rec = "whoosh", vol = 0.7, speed = 0.95, from = 0.06 },
		{ rec = "crack", vol = 0.15, speed = 1.5, from = 0.2, len = 0.5 },
		{ rec = "tri", vol = 0.4, speed = TRI * st(7), at = 0.04, len = 0.5 },
		{ rec = "tri", vol = 0.5, speed = TRI * st(12), at = 0.11, len = 1.1 },
		{ rec = "shimmer2", vol = 1.0, speed = 1.0, at = 0.06, from = 1.8, len = 1.0 },
	} },
	-- boost: thump, rising hiss, the octave C and the G above it
	Boost = { layers = {
		{ rec = "thump", vol = 0.75, speed = 1.25, from = 0.05, len = 0.9 },
		{ rec = "rise", vol = 0.75, speed = 1.3, from = 0.15, len = 0.8 },
		{ rec = "whoosh", vol = 0.5, speed = 0.8, at = 0.02, from = 0.06 },
		{ rec = "tri", vol = 0.5, speed = TRI * st(12), at = 0.05, len = 1.0 },
		{ rec = "tri", vol = 0.34, speed = TRI * st(19), at = 0.12, len = 0.9 },
		{ rec = "shimmer2", vol = 1.0, speed = 1.0, at = 0.05, from = 1.8, len = 1.0 },
	} },
	-- the tip stops: crack, brake, thump; the crown's own notes come from Sfx.crown, then one last high C
	Stop = { layers = {
		{ rec = "crack", vol = 0.22, speed = 1.2, from = 0.45, len = 0.9 },
		{ rec = "brake", vol = 0.7, speed = 1.05, from = 2.25, len = 0.75 },
		{ rec = "thump", vol = 0.55, speed = 1.1, from = 0.05, len = 1.0 },
		{ rec = "tri", vol = 0.55, speed = TRI * st(12), at = 0.3, len = 1.4 },
		{ rec = "shimmer", vol = 1.5, speed = 1.0, at = 0.15, from = 0.5, len = 1.5 },
	} },
	-- the leap: whoosh off the ice, G, and at the top of the flip a second whoosh and the high D
	Leap = { layers = {
		{ rec = "whoosh", vol = 0.8, speed = 0.9, from = 0.06 },
		{ rec = "rise", vol = 0.45, speed = 1.45, from = 0.15, len = 0.6 },
		{ rec = "tri", vol = 0.4, speed = TRI * st(7), at = 0.03, len = 0.5 },
		{ rec = "whoosh", vol = 0.45, speed = 1.25, at = 0.28, from = 0.06 },
		{ rec = "tri", vol = 0.48, speed = TRI * st(14), at = 0.3, len = 1.0 },
	} },
	-- the landing: a deep thump, skates biting, then C and E ringing out over a shimmer
	Land = { layers = {
		{ rec = "thump", vol = 1.0, speed = 0.9, from = 0.05, len = 1.4 },
		{ rec = "plant", vol = 0.35, speed = 1.0, from = 1.28, len = 0.6 },
		{ rec = "glass", vol = 0.16, speed = 1.5, from = 1.25, len = 0.45 },
		{ rec = "tri", vol = 0.5, speed = TRI * st(12), at = 0.05, len = 1.3 },
		{ rec = "tri", vol = 0.36, speed = TRI * st(16), at = 0.11, len = 1.2 },
		{ rec = "shimmer", vol = 1.3, speed = 1.0, at = 0.06, from = 0.5, len = 1.3 },
	} },
	-- a hard turn bites into the ice: the skate scrape, a little higher each time it is harder
	Carve = { minGap = 0.8, layers = {
		{ rec = "brake", vol = 0.55, speed = { 1.1, 1.3 }, from = 2.3, len = 0.5 },
		{ rec = "whoosh", vol = 0.3, speed = { 0.7, 0.85 }, from = 0.06 },
	} },
	-- old ice letting go, far behind: soft low clinks
	Crumble = { minGap = 0.35, layers = {
		{ rec = "clink", vol = 0.07, speed = { 0.38, 0.6 }, from = 0.07, len = 0.4 },
	} },
	ShardHit = { minGap = 0.3, layers = {
		{ rec = "clink", vol = 0.09, speed = { 0.8, 1.25 }, from = 0.07, len = 0.3 },
	} },
}

local LOOPS: { [string]: { id: number, volume: number } } = {
	Rush = { id = 9120610116, volume = 0.34 }, -- airy rushing tone: speed over the ice
	Roar = { id = 9120610374, volume = 0.3 }, -- deeper rush: boosting
	Crackle = { id = 9114858605, volume = 0.14 }, -- ice forming at the tip (a spiky recording, so kept low)
}
Sfx.LOOPS = LOOPS

local MAIN, NOTES = 12, 8
local mainSpeakers: { Part } = {}
local noteSpeakers: { Part } = {}
local nextMain, nextNote = 1, 1
local lastPlayed: { [string]: number } = {}
local tokens: { [Sound]: number } = {}
local fades: { [Sound]: Tween } = {}
local group: SoundGroup? = nil
-- the climbing run of notes while boosting
local runStep = 0
local lastPop = -10
local rng = Random.new()

local function setup(sound: Sound, id: number)
	sound.SoundId = "rbxassetid://" .. id
	sound.RollOffMode = Enum.RollOffMode.InverseTapered
	sound.RollOffMinDistance = 35
	sound.RollOffMaxDistance = 500
	sound.SoundGroup = group
end

function Sfx.init()
	local g = SoundService:FindFirstChild("IceSlide")
	if g and g:IsA("SoundGroup") then
		group = g
	end
	-- start loading every recording now, so the first slide is not silent
	local seen: { [number]: boolean } = {}
	local preload = Instance.new("Folder")
	preload.Name = "IceSlidePreload"
	preload.Archivable = false
	local function add(id: number)
		if not seen[id] then
			seen[id] = true
			local s = Instance.new("Sound")
			s.Name = tostring(id)
			s.SoundId = "rbxassetid://" .. id
			s.Volume = 0
			s.Parent = preload
		end
	end
	for _, id in REC do
		add(id)
	end
	for _, def in LOOPS do
		add(def.id)
	end
	preload.Parent = SoundService
end

local function speaker(pool: { Part }, index: number, position: Vector3): Part
	local part = pool[index]
	if not part or not part.Parent then
		part = Instance.new("Part")
		part.Name = "IceSpeaker"
		part.Size = Vector3.new(0.2, 0.2, 0.2)
		part.Transparency = 1
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.Parent = VFX.world()
		pool[index] = part
	end
	part.Position = position
	return part
end

local function pick(value: any): number
	if typeof(value) == "table" then
		return value[1] + rng:NextNumber() * (value[2] - value[1])
	end
	return value or 0
end

-- Plays one layer on a speaker. key keeps layers that share a recording apart.
local function playLayer(part: Part, key: string, layer: Layer, scale: number)
	local sound = part:FindFirstChild(key) :: Sound?
	if not sound then
		local s = Instance.new("Sound")
		s.Name = key
		setup(s, REC[layer.rec])
		s.Parent = part
		sound = s
	end
	local s = sound :: Sound
	local token = (tokens[s] or 0) + 1
	tokens[s] = token
	local function start()
		if tokens[s] ~= token or not s.Parent then
			return
		end
		-- a fade-out still running from this speaker's last sound would drag the new one to silence
		local running = fades[s]
		if running then
			running:Cancel()
			fades[s] = nil
		end
		s.Volume = layer.vol * scale * Sfx.Volume
		s.PlaybackSpeed = pick(layer.speed)
		s.TimePosition = pick(layer.from)
		s:Play()
		local len = layer.len
		if len then
			task.delay(len, function()
				if tokens[s] == token and s.Parent then
					local fade = TweenService:Create(s, TweenInfo.new(0.16), { Volume = 0 })
					fades[s] = fade
					fade:Play()
					task.delay(0.18, function()
						if fades[s] == fade then
							fades[s] = nil
						end
						if tokens[s] == token and s.Parent then
							s:Stop()
						end
					end)
				end
			end)
		end
	end
	local at = layer.at
	if at and at > 0 then
		task.delay(at, start)
	else
		start()
	end
end

-- Plays a named sound at a place in the world. scale multiplies its volume.
function Sfx.play(name: string, position: Vector3, scale: number?)
	local def = SOUNDS[name]
	if not def then
		return
	end
	local now = os.clock()
	if def.minGap and now - (lastPlayed[name] or -10) < def.minGap then
		return
	end
	lastPlayed[name] = now
	local part = speaker(mainSpeakers, nextMain, position)
	nextMain = nextMain % MAIN + 1
	for i, layer in def.layers do
		playLayer(part, layer.rec .. i, layer, scale or 1)
	end
end

-- One glass note. semitones are measured from E6 (see SCALE and ARPEGGIO).
local function note(semitones: number, position: Vector3, volume: number)
	local part = speaker(noteSpeakers, nextNote, position)
	nextNote = nextNote % NOTES + 1
	playLayer(part, "note", { rec = "tink", vol = volume, speed = TINK * st(semitones), from = 0.095, len = 0.7 }, 1)
end

-- A crown crystal pops: the order-th note of the arpeggio, so seven crystals play a run up.
function Sfx.crown(order: number, position: Vector3)
	local i = math.clamp(order, 1, #ARPEGGIO)
	note(ARPEGGIO[i], position, 0.22 + 0.012 * i)
end

--[[ A rim crystal pops while riding. energy 0..1 = boosting.
	Cruising: a quiet note now and then, picked from the low octave (a wind-chime).
	Boosting: every pop is the next note up the scale, so the run climbs for as long as the boost
	lasts, and falls back when it ends. ]]
function Sfx.pop(position: Vector3, energy: number)
	local now = os.clock()
	local boosting = energy > 0.45
	local gap = boosting and 0.085 or 0.2
	if now - lastPop < gap then
		return
	end
	if boosting then
		if now - lastPop > 0.7 then
			runStep = 0
		end
		runStep = math.min(runStep + 1, #SCALE)
		local step = runStep
		if step == #SCALE and rng:NextNumber() < 0.5 then
			step -= 2 -- at the top, flutter between the two highest notes of the chord
		end
		note(SCALE[step], position, 0.16 + 0.012 * step)
	else
		runStep = 0
		note(SCALE[rng:NextInteger(1, 6)], position, 0.1)
	end
	lastPop = now
end

-- A looping sound on a part; silent until its Volume is raised. The caller owns it.
function Sfx.loop(name: string, parent: Instance): Sound?
	local def = LOOPS[name]
	if not def then
		return nil
	end
	local s = Instance.new("Sound")
	s.Name = name
	setup(s, def.id)
	s.Looped = true
	s.Volume = 0
	s.Parent = parent
	s:Play()
	return s
end

-- For checks: which recordings have loaded.
function Sfx.report(): string
	local folder = SoundService:FindFirstChild("IceSlidePreload")
	local out = {}
	if folder then
		for _, s in folder:GetChildren() do
			if s:IsA("Sound") then
				table.insert(out, s.Name .. (s.IsLoaded and " loaded " or " NOT LOADED ") .. string.format("%.1fs", s.TimeLength))
			end
		end
	end
	return table.concat(out, "\n")
end

return Sfx
