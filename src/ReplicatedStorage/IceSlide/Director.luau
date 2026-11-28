--!strict
--[[
	Director (client): the cutscene angles. It only works out where a filming camera should be;
	RideCam moves the real camera. The shots follow one another and glide from one to the next
	(no cuts, no fades):

		hero    over the shoulder and close: the rider low in the frame, the tip ahead
		side    level with the rider, on the inside of the turn, the slide stretching ahead
		front   just past the ice tip, looking back as the ice grows towards the lens
		high    above and behind, looking down the curve of the slide
		flyby   races ahead, stops beside the path and follows the rider past with a long lens
		low     beside the keel, looking up past the icicles

	Every shot keeps the rider and the tip in the picture. Edit SHOTS to change the order, the
	length of each shot or its lens.
]]
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local UP = Vector3.yAxis
local BLEND = 0.8 -- seconds to glide from one shot to the next

local Director = {}

export type Subject = {
	pos: Vector3, -- the rider
	tan: Vector3, -- the way the rider is going
	tip: Vector3, -- the ice tip
	lean: number, -- side force, + = turning right
	speed: number,
}

local SHOTS = {
	{ name = "hero", time = 3.6, fov = 68 },
	{ name = "side", time = 3.4, fov = 56 },
	{ name = "front", time = 3.2, fov = 52 },
	{ name = "high", time = 3.2, fov = 60 },
	{ name = "flyby", time = 4.2, fov = 50 }, -- its lens follows the distance (see step)
	{ name = "low", time = 3.4, fov = 72 },
}
local RIDER_HEIGHT = 4.9
local FLYBY_FILL = 0.22 -- share of the picture's height the rider keeps during the flyby
local FLYBY_PASS = 0.52 -- the rider passes the flyby camera this far through the shot
local FLYBY_NEAR = 7 -- the flyby camera steps aside rather than let the rider (or the ice) pass closer than this
local FLYBY_FAR = 150 -- once the rider is this far past it, the flyby ends early

local index, shotT = 1, 0
local sideSign = 1
local flyPos = Vector3.zero
local fromOffset, fromLook, fromFov = Vector3.zero, Vector3.zero, 70
local lastOffset, lastLook, lastFov = Vector3.new(0, 5, 15), Vector3.zero, 70

-- Where this shot wants the camera and what it looks at, both measured from the rider.
local function shot(name: string, v: Subject): (Vector3, Vector3)
	local tan = v.tan
	local flat = Vector3.new(tan.X, 0, tan.Z)
	flat = flat.Magnitude > 0.05 and flat.Unit or Vector3.zAxis
	local right = flat:Cross(UP)
	local toTip = v.tip - v.pos
	if toTip.Magnitude > 60 or toTip.Magnitude < 1 then
		toTip = tan * 13 - UP * 3
	end
	-- "up" measured from the slide's own slope, so a climb or a dive frames like level flight
	local lift = UP - tan * tan.Y
	lift = lift.Magnitude > 0.05 and lift.Unit or UP
	if name == "hero" then
		return -tan * 10.5 + UP * 5.4 + right * (4.4 * sideSign), toTip * 0.8 + UP * 0.6
	elseif name == "side" then
		-- stands further off the longer and the steeper the slide ahead is, so the rider and the tip both fit
		local away = 10 + 0.3 * toTip.Magnitude + 0.9 * math.abs(toTip.Y)
		return toTip * 0.3 + right * (away * sideSign) + UP * 1.8, toTip * 0.45 + UP * 0.6
	elseif name == "front" then
		return toTip + tan * 9 + UP * 4.2 + right * (3 * sideSign), toTip * 0.4
	elseif name == "high" then
		return lift * 12.5 - tan * 11 + right * (4 * sideSign), tan * 8
	elseif name == "flyby" then
		local off = flyPos - v.pos
		if off.Magnitude < FLYBY_NEAR then
			off = (off.Magnitude > 0.1 and off.Unit or right * sideSign) * FLYBY_NEAR
		end
		return off, UP * 0.4
	end
	return -tan * 8.5 - lift * 3.3 + right * (6.5 * sideSign), tan * 5 + lift * 0.8
end

-- The flyby camera stands still, so it must not end up under the ground.
local function aboveGround(spot: Vector3): Vector3
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.RespectCanCollide = true
	local skip: { Instance } = {}
	for _, name in { "IceSlideWorld", "IceSlideFX" } do
		local folder = Workspace:FindFirstChild(name)
		if folder then
			table.insert(skip, folder)
		end
	end
	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	if character then
		table.insert(skip, character)
	end
	params.FilterDescendantsInstances = skip
	local hit = Workspace:Raycast(spot + UP * 80, -UP * 160, params)
	if hit and spot.Y < hit.Position.Y + 3 then
		return Vector3.new(spot.X, hit.Position.Y + 3, spot.Z)
	end
	return spot
end

local function begin(i: number, v: Subject)
	index = i
	shotT = 0
	fromOffset, fromLook, fromFov = lastOffset, lastLook, lastFov
	sideSign = v.lean >= 0 and 1 or -1
	if SHOTS[i].name == "flyby" then
		-- a fixed spot beside the path, far enough ahead that the rider reaches it mid-shot
		local flat = Vector3.new(v.tan.X, 0, v.tan.Z)
		flat = flat.Magnitude > 0.05 and flat.Unit or Vector3.zAxis
		local ahead = math.clamp(v.speed, 30, 120) * SHOTS[i].time * FLYBY_PASS
		flyPos = aboveGround(v.pos + v.tan * ahead + flat:Cross(UP) * (9 * sideSign) + UP * 2.2)
	end
end

-- Starts the sequence, gliding in from where the camera is right now.
function Director.reset(v: Subject, camera: CFrame, fov: number)
	lastOffset = camera.Position - v.pos
	lastLook = camera.LookVector * 10
	lastFov = fov
	begin(1, v)
end

-- One frame on. Returns the camera's place and its target (both measured from the rider) and the lens.
function Director.step(dt: number, v: Subject): (Vector3, Vector3, number)
	shotT += dt
	local over = shotT >= SHOTS[index].time
	if SHOTS[index].name == "flyby" and shotT > 1.2 and (flyPos - v.pos).Magnitude > FLYBY_FAR then
		over = true -- the rider turned away or is long gone
	end
	if over then
		begin(index % #SHOTS + 1, v)
	end
	local s = SHOTS[index]
	local offset, look = shot(s.name, v)
	local b = math.clamp(shotT / BLEND, 0, 1)
	b = b * b * (3 - 2 * b)
	offset = fromOffset:Lerp(offset, b)
	look = fromLook:Lerp(look, b)
	local lens = s.fov
	if s.name == "flyby" then
		-- a long lens while the rider is far off, opening as they come past
		local d = math.max((flyPos - v.pos).Magnitude, 1)
		lens = math.clamp(math.deg(2 * math.atan(RIDER_HEIGHT / (2 * FLYBY_FILL * d))), 16, s.fov + 8)
	end
	local fov = fromFov + (lens - fromFov) * b
	lastOffset, lastLook, lastFov = offset, look, fov
	return offset, look, fov
end

return Director
