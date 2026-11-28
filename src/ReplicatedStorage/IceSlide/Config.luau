--!strict
--[[
	Ice Slide: every number you may want to tune lives here.
	Distances are studs, speeds studs per second, angles degrees, times seconds.
]]
local Config = {
	DEBUG = false, -- true = the controller publishes its numbers as attributes on the player (IceState, IceSpeed, ...)

	Keys = {
		Toggle = Enum.KeyCode.E, -- start / stop the slide
		JumpOff = Enum.KeyCode.Space, -- leap off the slide
		Boost = Enum.KeyCode.LeftShift, -- hold
		Camera = Enum.KeyCode.C, -- cutscene camera angles on / off (while riding, or during the automatic run)
		Demo = Enum.KeyCode.G, -- the character flies a set run on its own, filmed with the cutscene angles
		PadToggle = Enum.KeyCode.ButtonX,
		PadJumpOff = Enum.KeyCode.ButtonA,
		PadBoost = Enum.KeyCode.ButtonR2,
	},

	Move = {
		CruiseSpeed = 58,
		FastSpeed = 76, -- holding forward
		SlowSpeed = 30, -- holding back
		BoostSpeed = 108,
		MinSpeed = 22,
		MaxSpeed = 140,
		SpeedResponse = 1.15, -- how fast the speed chases its target (per second)
		SlopePull = 30, -- diving adds speed, climbing costs speed (studs/s^2 at a vertical slope)
		StartSpeed = 26,

		LeadTime = 0.24, -- the ice tip stays this far ahead of the feet, in seconds of travel
		LeadMin = 10,
		LeadMax = 22,
		LeadCatchUp = 6,

		TurnRateMax = 138, -- degrees per second
		SideForceMax = 150, -- limits the turn rate at speed (studs/s^2)
		TurnResponse = 9,
		PitchLimit = 72,
		StrafeAngle = 70, -- how far left/right keys swing the aim away from the camera

		BankGravity = 110, -- lower = the slide banks harder into turns
		BankMax = 45,
		BankResponse = 6,

		GroundClearance = 0.55, -- height of the riding surface over the ground when skimming it
		GroundLookAhead = 12,
		WallLookAhead = 10,

		JumpOffUp = 48,
		JumpOffForward = 0.85, -- share of the slide speed kept on a jump off
		StopDistance = 9.5, -- where the feet come to rest behind the tip on a stop
		StopBrake = 70,
		RestartCooldown = 0.35,
	},

	Ice = {
		Segment = 2.5, -- distance between cross-sections (chunk length must stay a multiple of the 10 stud material tile)
		HalfWidth = 2.7,
		BoostHalfWidth = 2.35,
		HeadTaper = 8, -- length of the pointed growing tip
		TailTaper = 6,
		Lifetime = 9, -- seconds a piece of ice lasts
		CrumbleTime = 0.6,
		CrumbleJitter = 0.38,
		FrostTime = 0.55, -- whitening before a piece crumbles
		FrostLength = 11, -- fresh ice is white for this far behind the tip, then clear blue (under the rider it is already clear)
		SettleTime = 1.2, -- a tip that has stopped clears in this time
		EdgeWobble = 0.34,
		KeelWobble = 0.45,
		MaxChunks = 60, -- ice pieces alive at once on one screen (each is 30 studs of slide); the engine fits about 95
		SpareChunks = 4,

		Material = Enum.Material.Ice,
		Color = Color3.new(1, 1, 1),
		Transparency = 0.22,
		Reflectance = 0,

		IcicleChance = 0.62,
		IcicleMin = 0.5,
		IcicleMax = 4.2,
		IcicleGrowTime = 0.75,
		CrystalChance = 0.42, -- per side, per cross-section, at cruise
		CrystalBoostChance = 0.8,
		CrystalMin = 0.7,
		CrystalMax = 2.6,
		CrystalGrowTime = 0.16,
		CrownSpikes = 7, -- the burst of big crystals where a slide starts on the ground or ends

		FloorFriction = 0.12,
		FloorWidth = 0.84, -- share of the full width that is solid to walk on
	},

	Camera = {
		-- Framing (third person, while riding): an over-the-shoulder hero shot. The rider sits in the
		-- lower left third and the ice tip, where the slide is being made, sits at the centre of the
		-- screen, never hidden behind the body. Checked by script: the tip is clear of the rider by
		-- about a stud on straights, climbs, dives and turns.
		Distance = 12.3, -- from the rider (the mouse wheel moves it closer or further)
		DistanceBoost = 1.5, -- extra studs back in a boost
		Elevation = 27, -- degrees above the line of the aim
		ElevationDive = 0.75, -- share of that taken off in a vertical dive (it is already looking down)
		ElevationClimb = 0.5, -- share taken off in a vertical climb
		Shoulder = 4.2, -- studs to the rider's right
		PivotUp = 1.1,
		LookAhead = 16, -- it looks at a point this far along the aim ...
		LookUp = 0.5,
		TipPull = 0.35, -- ... pulled this share of the way towards the ice tip, so it leans into a carve
		FollowAlong = 3.6, -- lower = the rider pulls further ahead while speeding up (it always closes again)
		FollowAcross = 18,
		LagMax = 5, -- the most the rider can pull ahead while speeding up, studs
		LagIn = 2.2, -- the most the rider drifts back towards the lens while braking, studs
		Swing = 2.4, -- studs the camera slides to the inside of a full turn
		Drift = 0.5, -- a slow hand-held sway, studs (0 = locked)
		RollShare = 0.2, -- share of the slide's bank that the camera rolls
		RollMax = 8,
		BoostShake = 0.35, -- degrees
		StartLift = 14, -- the aim starts this many degrees above where your camera was looking, so the picture keeps looking the same way as the ride camera takes over
		GroundLift = 6, -- from the ground the aim starts at least this high, so the slide takes off
		BlendIn = 0.6, -- seconds to glide from your camera into the ride camera
		BlendOut = 0.5,
		BlendOutLeap = 0.9,
		MouseDegrees = 0.5, -- per pixel, times your own camera sensitivity
		StickDegrees = 150, -- per second, right stick

		-- Lens: exactly your own field of view when the slide starts, and it stays there while you just
		-- cruise. It moves with what you do: a boost opens it wide, a dive and a hard turn open it a
		-- little, a climb closes it.
		FovCruise = 3, -- added by the time you reach cruise speed
		FovFast = 21, -- added on top at full boost speed
		FovDive = 12, -- added in a vertical dive
		FovClimb = 6, -- taken off in a vertical climb
		FovTurn = 5, -- added in a hard turn
		FovResponse = 5,
		FovPunch = 9, -- a kick wider at a boost or a leap, then it settles
		WindFrom = 68, -- speed lines start at this speed
	},

	Pose = {
		Crouch = 0.4, -- how far the hips drop while riding
		BoostCrouch = 0.72,
		StanceYaw = 58, -- body turned sideways like a surfer (0 = facing straight ahead)
		FootForward = 1.0,
		FootBack = 0.95,
		FootSide = 0.2,
		LeanForward = 12, -- the resting forward fold of the stance
		BlendIn = 0.25,
		BlendOut = 0.22,

		-- The lean. The body balances on the feet against what it feels: gravity plus its own
		-- acceleration. Turning leans it into the turn, braking leans it back, speeding up and
		-- climbing lean it forward.
		BalanceGravity = 85, -- lower = leans further for the same push
		CarveLean = 9, -- extra degrees into a turn at full side force (on top of the slide's own bank)
		SideForceFull = 105, -- the side force that counts as a full carve (studs/s^2)
		AheadLean = 3.5, -- degrees of lean that start early, per radian/second the ice tip is turning
		AheadTwist = 0.2, -- how far the shoulders open towards a coming turn
		ForeShare = 0.5, -- how much of the forward / back balance shows
		MaxSide = 22,
		MaxFore = 22,
		LoadCrouch = 0.4, -- hips sink this much at full load (bottom of a dive)
	},

	Net = {
		SendInterval = 0.12,
		MaxRingsPerMessage = 14,
		MaxMessagesPerSecond = 24,
		MaxReach = 90, -- a cross-section must be this close to the sender's character
	},

	Demo = {
		HomeRadius = 230, -- the automatic run turns back when it gets this far from where it started
		Film = true, -- the automatic run is filmed by the moving camera (the Demo camera key switches it)
	},
}

return Config
