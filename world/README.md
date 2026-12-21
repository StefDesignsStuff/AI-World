# The world file

`planet.world` is THE planet: heights, biomes, water, rivers and every tree and rock.
The game loads it on start. If it doesn't exist, the game generates a planet from the
seed in `tuning.cfg` instead (press Ctrl+S to save it here).

Edit it in game: press **Tab** for edit mode, then **Ctrl+S** to save. Commit the file
to git like any other file, so every change to the planet is kept and can be undone.

To start over from the seed, delete this file (or set `use_saved_world=0` in tuning.cfg).
