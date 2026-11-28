--!strict
--[[
	IceMesh (client only)

	Live ice chunk meshes. One chunk = RINGS cross-sections of the slide (a clear shell with a cloudy
	core inside) plus SPIKES slots (icicles and rim crystals). The triangles never change after a chunk
	is built: growing, melting and reuse only move vertices and change colours, so a chunk can be
	pooled and used again for free.

	Memory: the engine allows only about 8 growable editable meshes at once, but many fixed-size
	ones. So the triangles are laid out once in a single growable template, and every chunk is a
	fixed-size copy of it (1 ms to make). A copy keeps the template's vertex and colour ids, so all
	chunks share the same id tables.

	Winding: AddTriangle(a, b, c) faces the side where (b - a):Cross(c - a) points at the viewer.
]]
local AssetService = game:GetService("AssetService")

local IceMesh = {}

IceMesh.SEGMENTS = 12
IceMesh.RINGS = IceMesh.SEGMENTS + 1
IceMesh.SPIKES = 34

-- Cross-section. x = fraction of the half width, y = studs (0 = the band the feet ride on).
-- TOP runs left to right, BOTTOM right to left; they meet on the outer edges with their own
-- vertices so the edge stays crisp.
local TOP = {
	{ -1.00, -0.06 }, { -0.90, 0.25 }, { -0.74, 0.06 }, { -0.30, 0.00 },
	{ 0.30, 0.00 }, { 0.74, 0.06 }, { 0.90, 0.25 }, { 1.00, -0.06 },
}
local BOTTOM = {
	{ 1.00, -0.06 }, { 0.70, -0.46 }, { 0.22, -0.74 }, { -0.22, -0.74 }, { -0.70, -0.46 }, { -1.00, -0.06 },
}
local CORE = { { -0.50, -0.19 }, { 0.00, -0.10 }, { 0.50, -0.19 }, { 0.00, -0.54 } }

local N_TOP, N_BOTTOM, N_CORE = #TOP, #BOTTOM, #CORE
local RING_VERTS = N_TOP + N_BOTTOM + N_CORE
IceMesh.RING_VERTS = RING_VERTS

-- flat lists for the per-frame loop: index 1..RING_VERTS = top, bottom, core
local PX: { number } = table.create(RING_VERTS)
local PY: { number } = table.create(RING_VERTS)
-- colour role per profile point: 1 rim, 2 channel, 3 belly, 4 core
local PROLE: { number } = table.create(RING_VERTS)
do
	for i, p in TOP do
		PX[i] = p[1]
		PY[i] = p[2]
		PROLE[i] = (i <= 2 or i >= N_TOP - 1) and 1 or 2
	end
	for i, p in BOTTOM do
		PX[N_TOP + i] = p[1]
		PY[N_TOP + i] = p[2]
		PROLE[N_TOP + i] = (i == 1 or i == N_BOTTOM) and 1 or 3
	end
	for i, p in CORE do
		PX[N_TOP + N_BOTTOM + i] = p[1]
		PY[N_TOP + N_BOTTOM + i] = p[2]
		PROLE[N_TOP + N_BOTTOM + i] = 4
	end
end
-- indices that sit on the outer edges and on the keel (they get the per-ring wobble)
local I_LEFT_A, I_LEFT_B = 1, N_TOP + N_BOTTOM
local I_RIGHT_A, I_RIGHT_B = N_TOP, N_TOP + 1
local I_KEEL_A, I_KEEL_B = N_TOP + 3, N_TOP + 4

IceMesh.ROLE_COLORS = {
	Color3.new(0.90, 0.97, 1.00), -- rim: frosted white
	Color3.new(0.42, 0.75, 1.00), -- channel: clear blue
	Color3.new(0.24, 0.55, 0.98), -- belly: deep blue
	Color3.new(0.94, 0.99, 1.00), -- core: cloudy white
}
IceMesh.SPIKE_COLORS = {
	Color3.new(0.40, 0.72, 1.00), -- root
	Color3.new(0.74, 0.92, 1.00), -- middle
	Color3.new(1.00, 1.00, 1.00), -- tip
}
IceMesh.UV_TILE_ALONG = 10 -- studs of slide per material tile (chunk length must be a multiple)
IceMesh.UV_TILE_ACROSS = 6

export type Chunk = {
	part: MeshPart,
	mesh: EditableMesh,
	origin: Vector3,
	ringVerts: { { number } },
	ringColors: { { number } },
	spikeVerts: { { number } },
	spikeColors: { { number } },
}

local ZERO = Vector3.zero

type Template = {
	mesh: EditableMesh,
	ringVerts: { { number } },
	ringColors: { { number } },
	spikeVerts: { { number } },
	spikeColors: { { number } },
}

local template: Template? = nil

-- Lays out the triangles of a chunk once, everything collapsed onto one point.
local function buildTemplate(segLength: number): Template?
	local ok, mesh = pcall(function()
		return AssetService:CreateEditableMesh()
	end)
	if not ok or not mesh then
		return nil
	end
	local RINGS, SEGMENTS, SPIKES = IceMesh.RINGS, IceMesh.SEGMENTS, IceMesh.SPIKES

	local ringVerts: { { number } } = table.create(RINGS)
	local ringColors: { { number } } = table.create(RINGS)
	local ringUVs: { { number } } = table.create(RINGS)
	for j = 1, RINGS do
		local verts = table.create(RING_VERTS)
		local uvs = table.create(RING_VERTS)
		local v = ((j - 1) * segLength) / IceMesh.UV_TILE_ALONG
		for i = 1, RING_VERTS do
			-- a tiny spread keeps the starting bounds from being a single point
			verts[i] = mesh:AddVertex(Vector3.new(PX[i] * 0.01, PY[i] * 0.01, -(j - 1) * 0.001))
			uvs[i] = mesh:AddUV(Vector2.new(PX[i] * 0.5 * (5.2 / IceMesh.UV_TILE_ACROSS) + 0.5, v))
		end
		ringVerts[j] = verts
		ringUVs[j] = uvs
		local cols = table.create(4)
		for role = 1, 4 do
			cols[role] = mesh:AddColor(IceMesh.ROLE_COLORS[role], 1)
		end
		ringColors[j] = cols
	end

	local function quad(ja: number, ia: number, ib: number)
		-- ring ja -> ja + 1, profile ia -> ib
		local a, b = ringVerts[ja], ringVerts[ja + 1]
		local ca, cb = ringColors[ja], ringColors[ja + 1]
		local ua, ub = ringUVs[ja], ringUVs[ja + 1]
		local f1 = mesh:AddTriangle(a[ia], a[ib], b[ib])
		mesh:SetFaceColors(f1, { ca[PROLE[ia]], ca[PROLE[ib]], cb[PROLE[ib]] })
		mesh:SetFaceUVs(f1, { ua[ia], ua[ib], ub[ib] })
		local f2 = mesh:AddTriangle(a[ia], b[ib], b[ia])
		mesh:SetFaceColors(f2, { ca[PROLE[ia]], cb[PROLE[ib]], cb[PROLE[ia]] })
		mesh:SetFaceUVs(f2, { ua[ia], ub[ib], ub[ia] })
	end
	-- the core goes in first so it is drawn under the shell
	local coreBase = N_TOP + N_BOTTOM
	for j = 1, SEGMENTS do
		for i = 1, N_CORE do
			quad(j, coreBase + i, coreBase + (i % N_CORE) + 1)
		end
	end
	for j = 1, SEGMENTS do
		for i = 1, N_TOP - 1 do
			quad(j, i, i + 1)
		end
		for i = 1, N_BOTTOM - 1 do
			quad(j, N_TOP + i, N_TOP + i + 1)
		end
	end

	-- spike slots: 4 sides x (2 lower triangles + 1 tip triangle), no shared vertices = hard facets
	local spikeVerts: { { number } } = table.create(SPIKES)
	local spikeColors: { { number } } = table.create(SPIKES)
	local uv0 = mesh:AddUV(Vector2.new(0.5, 0.5))
	for s = 1, SPIKES do
		local verts = table.create(36)
		local cols = {
			mesh:AddColor(IceMesh.SPIKE_COLORS[1], 1),
			mesh:AddColor(IceMesh.SPIKE_COLORS[2], 1),
			mesh:AddColor(IceMesh.SPIKE_COLORS[3], 1),
		}
		for side = 0, 3 do
			local base = side * 9
			for k = 1, 9 do
				verts[base + k] = mesh:AddVertex(ZERO)
			end
			local fa = mesh:AddTriangle(verts[base + 1], verts[base + 2], verts[base + 3])
			mesh:SetFaceColors(fa, { cols[1], cols[1], cols[2] })
			mesh:SetFaceUVs(fa, { uv0, uv0, uv0 })
			local fb = mesh:AddTriangle(verts[base + 4], verts[base + 5], verts[base + 6])
			mesh:SetFaceColors(fb, { cols[1], cols[2], cols[2] })
			mesh:SetFaceUVs(fb, { uv0, uv0, uv0 })
			local fc = mesh:AddTriangle(verts[base + 7], verts[base + 8], verts[base + 9])
			mesh:SetFaceColors(fc, { cols[2], cols[2], cols[3] })
			mesh:SetFaceUVs(fc, { uv0, uv0, uv0 })
		end
		spikeVerts[s] = verts
		spikeColors[s] = cols
	end

	return {
		mesh = mesh,
		ringVerts = ringVerts,
		ringColors = ringColors,
		spikeVerts = spikeVerts,
		spikeColors = spikeColors,
	}
end

--[[ Builds one blank chunk (everything collapsed onto its origin). Yields. Returns nil if the
	engine refuses to make another mesh (out of its memory budget). ]]
function IceMesh.build(segLength: number): Chunk?
	local t = template
	if not t then
		t = buildTemplate(segLength)
		if not t then
			return nil
		end
		template = t
	end
	local ok, mesh = pcall(function()
		return AssetService:CreateEditableMeshAsync(Content.fromObject(t.mesh), { FixedSize = true })
	end)
	if not ok or not mesh then
		return nil
	end
	local okPart, part = pcall(function()
		return AssetService:CreateMeshPartAsync(Content.fromObject(mesh), {
			CollisionFidelity = Enum.CollisionFidelity.Box,
			RenderFidelity = Enum.RenderFidelity.Precise,
		})
	end)
	if not okPart or not part then
		mesh:Destroy()
		return nil
	end
	part.Name = "IceChunk"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = true
	part.Archivable = false

	return {
		part = part,
		mesh = mesh,
		origin = ZERO,
		ringVerts = t.ringVerts,
		ringColors = t.ringColors,
		spikeVerts = t.spikeVerts,
		spikeColors = t.spikeColors,
	}
end

-- Frees the template (when the power shuts down, and in tests).
function IceMesh.reset()
	if template then
		template.mesh:Destroy()
		template = nil
	end
end

-- Puts a chunk at a new place in the world. All positions written afterwards are world positions.
function IceMesh.place(chunk: Chunk, origin: Vector3)
	chunk.origin = origin
	chunk.part.CFrame = CFrame.new(origin)
end

--[[ One cross-section.
	centre/right/up: the frame of the slide here (world). halfW: half width in studs.
	gW: 0..1+ width growth, gT: thickness growth. jitL/jitR: extra reach of the two outer edges
	(fraction of the half width). keel: depth multiplier of the keel. ]]
function IceMesh.setRing(
	chunk: Chunk, j: number, centre: Vector3, right: Vector3, up: Vector3,
	halfW: number, gW: number, gT: number, jitL: number, jitR: number, keel: number
)
	local mesh = chunk.mesh
	local verts = chunk.ringVerts[j]
	local base = centre - chunk.origin
	local rw = right * (halfW * gW)
	local ut = up * gT
	for i = 1, RING_VERTS do
		mesh:SetPosition(verts[i], base + rw * PX[i] + ut * PY[i])
	end
	if jitL ~= 0 then
		local p = base + rw * (PX[I_LEFT_A] * (1 + jitL)) + ut * PY[I_LEFT_A]
		mesh:SetPosition(verts[I_LEFT_A], p)
		mesh:SetPosition(verts[I_LEFT_B], p)
	end
	if jitR ~= 0 then
		local p = base + rw * (PX[I_RIGHT_A] * (1 + jitR)) + ut * PY[I_RIGHT_A]
		mesh:SetPosition(verts[I_RIGHT_A], p)
		mesh:SetPosition(verts[I_RIGHT_B], p)
	end
	if keel ~= 1 then
		mesh:SetPosition(verts[I_KEEL_A], base + rw * PX[I_KEEL_A] + ut * (PY[I_KEEL_A] * keel))
		mesh:SetPosition(verts[I_KEEL_B], base + rw * PX[I_KEEL_B] + ut * (PY[I_KEEL_B] * keel))
	end
end

-- Colour of one cross-section: every role colour pulled towards white by `frost` (0..1).
function IceMesh.setRingFrost(chunk: Chunk, j: number, frost: number)
	local mesh = chunk.mesh
	local cols = chunk.ringColors[j]
	local white = Color3.new(1, 1, 1)
	for role = 1, 4 do
		mesh:SetColor(cols[role], IceMesh.ROLE_COLORS[role]:Lerp(white, frost))
	end
end

export type Spike = {
	base: Vector3, -- world
	axis: Vector3, -- unit
	e1: Vector3, e2: Vector3, -- base ring directions (e1:Cross(e2) = axis)
	f1: Vector3, f2: Vector3, -- middle ring directions (twisted)
	length: number,
	radius: number,
	mid: number, -- where the middle ring sits, 0..1 of the length
	midRadius: number, -- its radius as a fraction of the base radius
	bend: Vector3, -- sideways drift of the tip (world, studs)
}

-- Fills in the directions of a spike from its axis and a twist angle.
function IceMesh.spikeFrame(axis: Vector3, twist: number, midTwist: number): (Vector3, Vector3, Vector3, Vector3)
	local ref = math.abs(axis.Y) < 0.9 and Vector3.yAxis or Vector3.xAxis
	local a = axis:Cross(ref).Unit
	local b = axis:Cross(a)
	local c, s = math.cos(twist), math.sin(twist)
	local e1 = a * c + b * s
	local e2 = axis:Cross(e1)
	local c2, s2 = math.cos(midTwist), math.sin(midTwist)
	local f1 = e1 * c2 + e2 * s2
	local f2 = axis:Cross(f1)
	return e1, e2, f1, f2
end

-- Writes a spike into a slot at growth g (0 = hidden, 1 = full size).
function IceMesh.setSpike(chunk: Chunk, slot: number, sp: Spike, g: number)
	local mesh = chunk.mesh
	local verts = chunk.spikeVerts[slot]
	local b = sp.base - chunk.origin
	if g <= 0 then
		for k = 1, 36 do
			mesh:SetPosition(verts[k], b)
		end
		return
	end
	local len = sp.length * g
	local r = sp.radius * (0.4 + 0.6 * math.min(g, 1))
	local rm = r * sp.midRadius
	local midP = b + sp.axis * (len * sp.mid) + sp.bend * (0.35 * g)
	local tip = b + sp.axis * len + sp.bend * g
	local b1, b2, b3, b4 = b + sp.e1 * r, b + sp.e2 * r, b - sp.e1 * r, b - sp.e2 * r
	local m1, m2, m3, m4 = midP + sp.f1 * rm, midP + sp.f2 * rm, midP - sp.f1 * rm, midP - sp.f2 * rm
	local function side(o: number, ba: Vector3, bb: Vector3, ma: Vector3, mb: Vector3)
		mesh:SetPosition(verts[o + 1], ba)
		mesh:SetPosition(verts[o + 2], bb)
		mesh:SetPosition(verts[o + 3], mb)
		mesh:SetPosition(verts[o + 4], ba)
		mesh:SetPosition(verts[o + 5], mb)
		mesh:SetPosition(verts[o + 6], ma)
		mesh:SetPosition(verts[o + 7], ma)
		mesh:SetPosition(verts[o + 8], mb)
		mesh:SetPosition(verts[o + 9], tip)
	end
	side(0, b1, b2, m1, m2)
	side(9, b2, b3, m2, m3)
	side(18, b3, b4, m3, m4)
	side(27, b4, b1, m4, m1)
end

-- Everything back onto one point (the chunk draws nothing) and colours back to normal.
function IceMesh.collapse(chunk: Chunk)
	local mesh = chunk.mesh
	for j = 1, IceMesh.RINGS do
		local verts = chunk.ringVerts[j]
		for i = 1, RING_VERTS do
			mesh:SetPosition(verts[i], ZERO)
		end
		local cols = chunk.ringColors[j]
		for role = 1, 4 do
			mesh:SetColor(cols[role], IceMesh.ROLE_COLORS[role])
		end
	end
	for s = 1, IceMesh.SPIKES do
		local verts = chunk.spikeVerts[s]
		for k = 1, 36 do
			mesh:SetPosition(verts[k], ZERO)
		end
	end
end

function IceMesh.destroy(chunk: Chunk)
	chunk.part:Destroy()
	chunk.mesh:Destroy()
end

return IceMesh
