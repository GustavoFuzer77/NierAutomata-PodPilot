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
| R / F | Pod up / down |
| E (hold) | Pod fire |

In pilot mode the camera orbits the Pod, your input only flies the Pod, and the character runs to the Pod when it
gets farther than the follow distance. The Pod stays within the max range of the character.

## Settings

NierFramework menu (Insert) > Scripts > **Pod Pilot**: speeds, max range, follow distance, invert strafe. **Save** writes
`nierframework/pod_pilot.cfg`.

## Known limitations

- Requires a NierFramework build with `nier.camera.set_focus`.
- The character only follows; she does not fight on her own yet.
