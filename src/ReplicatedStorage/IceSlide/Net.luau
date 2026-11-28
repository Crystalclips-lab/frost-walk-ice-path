--!strict
--[[
	Net (client side): tells the server about the local slide so every other player can draw it.
	Only the cross-sections are sent, a few at a time; each client builds the ice itself.

	Messages (client -> server -> the other clients, who get the sender's UserId first):
		START seed, position, direction, up, startedOnGround
		RINGS index of the first ring, { position, direction, up, energy, ... }
		STOP  "stop" (came to a halt, crystal crown), "jump" or "cut"
]]
local Config = require(script.Parent.Config)

local NET = Config.Net

local Net = {}
Net.START, Net.RINGS, Net.STOP = 1, 2, 3

local remote: RemoteEvent? = nil
local queue: { any } = {}
local queued = 0
local firstIndex = 1
local lastSend = 0

function Net.init(onMessage: (...any) -> ())
	task.spawn(function()
		local folder = script.Parent:WaitForChild("Remotes", 10)
		local ev = folder and folder:WaitForChild("Stream", 10)
		if ev and ev:IsA("RemoteEvent") then
			remote = ev
			ev.OnClientEvent:Connect(onMessage)
		end
	end)
end

function Net.sendStart(seed: number, pos: Vector3, dir: Vector3, up: Vector3, grounded: boolean)
	table.clear(queue)
	queued = 0
	firstIndex = 1
	if remote then
		remote:FireServer(Net.START, seed, pos, dir, up, grounded)
	end
end

function Net.queueRing(pos: Vector3, dir: Vector3, up: Vector3, energy: number)
	local n = #queue
	queue[n + 1] = pos
	queue[n + 2] = dir
	queue[n + 3] = up
	queue[n + 4] = energy
	queued += 1
	if queued >= NET.MaxRingsPerMessage then
		Net.flush(os.clock(), true)
	end
end

function Net.flush(now: number, force: boolean)
	if queued == 0 then
		return
	end
	if not force and now - lastSend < NET.SendInterval and queued < NET.MaxRingsPerMessage then
		return
	end
	if remote then
		remote:FireServer(Net.RINGS, firstIndex, queue)
	end
	firstIndex += queued
	queue = {}
	queued = 0
	lastSend = now
end

function Net.sendStop(mode: string)
	Net.flush(os.clock(), true)
	if remote then
		remote:FireServer(Net.STOP, mode)
	end
end

return Net
