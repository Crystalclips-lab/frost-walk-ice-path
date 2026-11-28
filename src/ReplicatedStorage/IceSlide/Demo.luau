--!strict
--[[
	Demo: flies a set run so the slide can be filmed from the free camera (the Demo key).
	It only chooses where to aim; everything else is the same slide the player rides.
]]
local Config = require(script.Parent.Config)

local Demo = {}

-- seconds, turn (degrees/second, + = left), climb (degrees), boost, weave size, weave period, "low" = hold until near the ground
local PROGRAM: { { any } } = {
	{ 1.6, 0, 34, false }, -- launch up
	{ 4.2, -62, 14, false }, -- climbing spiral to the right
	{ 1.5, 0, -36, true }, -- dive with a boost
	{ 1.4, 72, 4, true }, -- hard left out of the dive
	{ 3.4, 0, 6, false, 66, 1.7 }, -- weave
	{ 1.7, 0, 44, true }, -- steep climb
	{ 1.5, 40, -4, false }, -- over the top to the left
	{ 6.0, 26, -46, false, 0, 1, "low" }, -- long dive back to the ground
	{ 3.2, 52, -6, false }, -- skim the ground in a wide left turn
	{ 1.8, -44, 18, false }, -- lift off again to the right
}

local yaw = 0
local home = Vector3.zero
local index = 1
local elapsed = 0

function Demo.reset(startYaw: number, startPos: Vector3)
	yaw = startYaw
	home = startPos
	index = 1
	elapsed = 0
end

-- Returns the aim (yaw, pitch in radians) and whether to boost.
function Demo.step(dt: number, pos: Vector3): (number, number, boolean)
	local step = PROGRAM[index]
	elapsed += dt
	local height = pos.Y - home.Y
	local done = elapsed >= step[1]
	if step[7] == "low" and height < 16 then
		done = true
	end
	if done then
		index = index % #PROGRAM + 1
		elapsed = 0
		step = PROGRAM[index]
	end
	local rate: number = step[2]
	if step[5] and step[5] ~= 0 then
		rate += step[5] * math.sin(elapsed / step[6] * 2 * math.pi)
	end
	local pitch: number = step[3]
	if height > 190 then
		pitch = math.min(pitch, -25) -- do not climb out of sight
	end
	-- too far from where it started: bend the run back
	local toHome = Vector3.new(home.X - pos.X, 0, home.Z - pos.Z)
	if toHome.Magnitude > Config.Demo.HomeRadius then
		local homeYaw = math.atan2(-toHome.X, -toHome.Z)
		local diff = (homeYaw - yaw + math.pi) % (2 * math.pi) - math.pi
		rate = math.deg(math.clamp(diff * 1.4, -1.15, 1.15))
	end
	yaw += math.rad(rate) * dt
	return yaw, math.rad(pitch), step[4] == true
end

return Demo
