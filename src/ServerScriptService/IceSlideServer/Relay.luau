--!strict
--[[
	Relay (server): the ice itself is drawn by each client, so all the server does is check what a
	player says about their own slide and pass it on to everyone else.

	Nothing a client sends is trusted: every value is checked for type, for being a real number, for
	being near that player's own character, for following on from the last piece, and for rate.
]]
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("IceSlide")
local Config = require(Shared:WaitForChild("Config"))

local NET = Config.Net
local SEGMENT = Config.Ice.Segment
local START, RINGS, STOP = 1, 2, 3

local Relay = {}

type Session = {
	active: boolean,
	nextIndex: number,
	lastPos: Vector3?,
	tokens: number,
	refilled: number,
}

local sessions: { [Player]: Session } = {}

local function isVector(v: any): boolean
	if typeof(v) ~= "Vector3" then
		return false
	end
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

local function isUnit(v: any): boolean
	return isVector(v) and math.abs(v.Magnitude - 1) < 0.05
end

local function isNumber(v: any): boolean
	return typeof(v) == "number" and v == v and math.abs(v) < 1e9
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return root
	end
	return nil
end

function Relay.start()
	local remote = Shared:WaitForChild("Remotes"):WaitForChild("Stream") :: RemoteEvent

	local function relay(sender: Player, ...: any)
		for _, other in Players:GetPlayers() do
			if other ~= sender then
				remote:FireClient(other, sender.UserId, ...)
			end
		end
	end

	local function open(player: Player)
		sessions[player] = { active = false, nextIndex = 1, lastPos = nil, tokens = NET.MaxMessagesPerSecond, refilled = os.clock() }
	end
	for _, player in Players:GetPlayers() do
		open(player)
	end
	Players.PlayerAdded:Connect(open)
	Players.PlayerRemoving:Connect(function(player)
		local session = sessions[player]
		if session and session.active then
			relay(player, STOP, "cut")
		end
		sessions[player] = nil
	end)

	remote.OnServerEvent:Connect(function(player: Player, op: any, a: any, b: any, c: any, d: any, e: any)
		local session = sessions[player]
		if not session then
			return
		end
		local now = os.clock()
		session.tokens = math.min(NET.MaxMessagesPerSecond, session.tokens + (now - session.refilled) * NET.MaxMessagesPerSecond)
		session.refilled = now
		if session.tokens < 1 then
			return
		end
		session.tokens -= 1

		if op == STOP then
			if session.active then
				session.active = false
				relay(player, STOP, (a == "stop" or a == "jump") and a or "cut")
			end
			return
		end

		local root = rootOf(player)
		if not root then
			return
		end
		if op == START then
			if not isNumber(a) or not isVector(b) or not isUnit(c) or not isUnit(d) then
				return
			end
			if (b - root.Position).Magnitude > NET.MaxReach then
				return
			end
			if session.active then
				relay(player, STOP, "cut")
			end
			session.active = true
			session.nextIndex = 1
			session.lastPos = nil
			relay(player, START, math.floor(a) % 16777216, b, c, d, e == true)
		elseif op == RINGS then
			if not session.active or not isNumber(a) or typeof(b) ~= "table" or a ~= session.nextIndex then
				return
			end
			local n = #b
			if n == 0 or n % 4 ~= 0 or n / 4 > NET.MaxRingsPerMessage then
				return
			end
			local last = session.lastPos
			local clean = table.create(n)
			for i = 1, n, 4 do
				local pos, dir, up, energy = b[i], b[i + 1], b[i + 2], b[i + 3]
				if not isVector(pos) or not isUnit(dir) or not isUnit(up) or not isNumber(energy) then
					return
				end
				if (pos - root.Position).Magnitude > NET.MaxReach then
					return
				end
				if last and (pos - last).Magnitude > SEGMENT * 2.2 then
					return
				end
				last = pos
				clean[i], clean[i + 1], clean[i + 2], clean[i + 3] = pos, dir, up, math.clamp(energy, 0, 1)
			end
			session.lastPos = last
			session.nextIndex += n / 4
			relay(player, RINGS, a, clean)
		end
	end)
end

return Relay
