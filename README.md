# Frost Walk | Camera-steered ice path

Frost Walk is a Roblox movement prototype. Aim with the mouse and the tip of an ice path follows your view. The rider follows a short distance behind the tip, on ice that has already formed. Older sections frost over and break away.

## Where to start

| File | What it does |
| --- | --- |
| [`Controller.luau`](src/ReplicatedStorage/IceSlide/Controller.luau) | Reads player input, steers the tip around the ground and walls, and moves the rider along the path. Start with `wantedAim`, `shape`, and `ride`. |
| [`Ribbon.luau`](src/ReplicatedStorage/IceSlide/Ribbon.luau) | Records evenly spaced cross-sections of the path, places the walkable floor, and ages out old ice. Start with `setHead` and `sample`. |
| [`IceMesh.luau`](src/ReplicatedStorage/IceSlide/IceMesh.luau) | Builds the visible ice with Roblox `EditableMesh` and updates the shapes of reusable chunks. |
| [`Relay.luau`](src/ServerScriptService/IceSlideServer/Relay.luau) | Checks and rate-limits incoming path updates before forwarding them to other players. [`Net.luau`](src/ReplicatedStorage/IceSlide/Net.luau) groups the updates and [`Replica.luau`](src/ReplicatedStorage/IceSlide/Replica.luau) draws the other riders' routes. |
| [`Config.luau`](src/ReplicatedStorage/IceSlide/Config.luau) | Holds the controls and tuning values for speed, steering, ice, and networking. |

Keeping the path tip ahead of the rider gives the controller a section of ice to sample for the rider's next position. The visible ice uses **object pooling**, which means spent mesh chunks go back into a pool so the system can reuse them. For multiplayer, clients exchange path cross-sections (called **rings** in the code) through the server and build the visible meshes on their own devices.

## Try it in Roblox Studio

If you have [Rojo 7](https://rojo.space/docs/v7/getting-started/installation/) installed, run this in the repository folder:

```sh
rojo build -o FrostWalkPreview.rbxlx
```

Open `FrostWalkPreview.rbxlx` in Roblox Studio and press **Play**. Use an R15 avatar for the custom riding stance.

| Control | Action |
| --- | --- |
| **E** | Start or stop the ride |
| **Mouse** | Aim the front of the path |
| **W / S** | Speed up or slow down |
| **A / D** | Turn farther left or right |
| **Left Shift** | Hold to boost |
| **Space** | Jump off |
| **C** | Toggle cinematic camera while riding |
| **G** | Toggle the scripted demo run |

The preview includes a simple test floor and the `Stream` RemoteEvent that carries multiplayer updates. The original place's particle templates are stored as Studio objects and are outside this source export, so the preview uses an empty `VFX` folder. Sounds reference Roblox audio asset IDs. Published experiences require the [Mesh / Image APIs setting](https://create.roblox.com/docs/reference/engine/classes/EditableMesh) to render the editable ice meshes.

## Review focus

Feedback is welcome on the steering and rider movement in `Controller`, and on how `Ribbon` records, reuses, and removes pieces of the path.
