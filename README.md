# Pod Pilot (NieR:Automata)

Fly the Pod freely while your character follows it on her own. Requires **NierFramework**.

## Install

Copy the `nierframework` folder of this mod into the game folder (next to `NieRAutomata.exe`), on top of an
existing NierFramework install.

## Controls

| Key | Action |
|---|---|
| G | Pilot mode on/off |
| W / A / S / D | Move the Pod (relative to the camera) |
| Space / Ctrl | Pod up / down |
| Light attack (game binding) | Pod fire |
| Heavy attack (game binding) | Pod program (special attack) |

In pilot mode the camera orbits the Pod at a fixed distance (mouse / stick still rotate it), your input only controls the Pod (the character ignores your keys and buttons), and the character runs to the Pod when it
gets farther than the follow distance. If an enemy comes within the engage range, she fights it. The Pod stays within the max range of the character.

## Settings

NierFramework menu (Insert) > Scripts > **Pod Pilot**: speeds, max range, follow distance, invert strafe, camera
distance / height, auto attack ranges. **Save** writes
`nierframework/pod_pilot.cfg`.

## Known limitations

- Requires a NierFramework build with `nier.camera.set_focus` and `nier.player.block_buttons`.
- The character's fighting is basic: she runs to the nearest enemy and spams light attacks.
