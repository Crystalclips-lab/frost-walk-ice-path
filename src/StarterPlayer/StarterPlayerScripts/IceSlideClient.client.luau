-- Ice Slide: starts the power on this player's game. All of it lives in ReplicatedStorage.IceSlide.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IceSlide = ReplicatedStorage:WaitForChild("IceSlide")
require(IceSlide:WaitForChild("Controller")).start()
