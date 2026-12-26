extends RefCounted
#
# The Ascension edition's Options rows: one per-improvement row for each look key
# (CLAUDE.md rule 5, "Menus"). OURS — nothing here exists in the original, and
# the Faithful edition never builds one.
#
# THE REGISTRY IS THE ONE PLACE A ROW IS DECLARED. A new look key (Settings.
# LOOK_FAITHFUL) gets its row by adding ONE line to ROWS: {key, label, group,
# choices[, names]}. `choices` are the values the row cycles through, in order,
# and must include the key's Faithful value (so Custom can always be walked back
# to Faithful; test_ascension_options holds every row to that). `names` are the
# labels shown for them, "On"/"Off" for a bool when omitted, the value itself
# otherwise. A group with no rows is not shown (Models stays hidden until a
# model key is registered).

# The order the Ascension page lists its groups (its tabs) in. "Display" is not a
# registry group: it names the ORIGINAL Graphics rows (groups_present() keeps it
# for the registry tests; the page has no Display tab).
const DISPLAY := "Display"
const GROUPS := ["Terrain", "Models", "Effects", "Spells", "Sky", "Interface"]

# There is no cap on a group's rows: a tab's list scrolls (ui/OptionsModel.gd).

const ROWS := [
	{"key": "terrain_quality", "label": "Ground art", "group": "Terrain",
		"choices": ["original", "enhanced"], "names": ["Faithful", "Ascension"]},
	{"key": "water_style", "label": "Water", "group": "Terrain",
		"choices": ["original", "stylised"], "names": ["Faithful", "Ascension"]},
	{"key": "coast_style", "label": "Coast", "group": "Terrain",
		"choices": ["original", "stylised"], "names": ["Faithful", "Ascension"]},
	{"key": "ground_scatter", "label": "Ground clutter", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "coast_rag", "label": "Coastline", "group": "Terrain",
		"choices": ["off", "eroded"], "names": ["Smooth", "Eroded"]},
	{"key": "ground_cavity", "label": "Hollows and ridges", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_moisture", "label": "Moist hollows", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "worn_paths", "label": "Worn paths", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "disturbed_earth", "label": "Disturbed earth", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_scars", "label": "Spell scars", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_macro", "label": "Lush and dry patches", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_edges", "label": "Crisp grass edges", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "cloud_shadows", "label": "Cloud shadows", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_contact", "label": "Ground contact shade", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "ground_shade", "label": "Ground light", "group": "Terrain",
		"choices": ["engine", "haze"],
		"names": ["Faithful", "Ascension"]},
	{"key": "ground_material", "label": "Ground materials", "group": "Terrain",
		"choices": ["original", "detail"], "names": ["Faithful", "Ascension"]},
	{"key": "rock_blend", "label": "Rock on steep faces", "group": "Terrain",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "hut_model", "label": "Buildings", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "guardpost_model", "label": "Guard Post", "group": "Models",
		"choices": ["fire_low", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "tower_lookout", "label": "Tower lookouts", "group": "Models",
		"choices": ["original", "v2"], "names": ["Faithful", "Ascension"]},
	{"key": "unit_model", "label": "People", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "carry_bundle", "label": "Carried wood", "group": "Models",
		"choices": ["simple", "meshy"], "names": ["Faithful", "Ascension"]},
	{"key": "tree_model", "label": "Trees", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "monument_model", "label": "Monuments", "group": "Models",
		"choices": ["meshy", "original"],
		"names": ["Ascension", "Faithful"]},
	{"key": "boat_model", "label": "Boats", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "balloon_model", "label": "Balloons", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "woodpile_model", "label": "Wood piles", "group": "Models",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "fireball_flinch", "label": "Fireball flinch", "group": "Effects",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "creature_model", "label": "Flying creatures", "group": "Models",
		"choices": ["meshy", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "talon_model", "label": "Reincarnation stones", "group": "Models",
		"choices": ["tribe", "ascension", "claw", "fork", "twin", "stack", "crescent", "original"],
		"names": ["Per tribe", "Carved", "Claw", "Forked", "Twin horns", "Stacked", "Crescent", "Faithful"]},
	{"key": "talon_blue", "label": "Blue stone", "group": "Models",
		"choices": ["crescent", "claw", "stack", "fork", "twin", "carved"],
		"names": ["Crescent", "Claw", "Stacked", "Forked", "Twin horns", "Carved"]},
	{"key": "talon_red", "label": "Red stone", "group": "Models",
		"choices": ["crescent", "claw", "stack", "fork", "twin", "carved"],
		"names": ["Crescent", "Claw", "Stacked", "Forked", "Twin horns", "Carved"]},
	{"key": "talon_yellow", "label": "Yellow stone", "group": "Models",
		"choices": ["crescent", "claw", "stack", "fork", "twin", "carved"],
		"names": ["Crescent", "Claw", "Stacked", "Forked", "Twin horns", "Carved"]},
	{"key": "talon_green", "label": "Green stone", "group": "Models",
		"choices": ["crescent", "claw", "stack", "fork", "twin", "carved"],
		"names": ["Crescent", "Claw", "Stacked", "Forked", "Twin horns", "Carved"]},
	{"key": "msaa", "label": "Anti-aliasing", "group": "Effects",
		"choices": [0, 1, 2, 3], "names": ["Off", "2x", "4x", "8x"]},
	{"key": "render_cap", "label": "High-resolution 3D", "group": "Effects",
		"choices": ["off", "auto"], "names": ["Native", "Capped (FSR)"]},
	{"key": "draw_cap", "label": "Animation frame rate", "group": "Effects",
		"choices": [40, 60], "names": ["40 (faithful)", "60"]},
	{"key": "flyby_smooth", "label": "Smooth flyby camera", "group": "Interface",
		"choices": [false, true]},
	{"key": "ssao", "label": "Ambient occlusion", "group": "Effects",
		"choices": [false, true]},
	{"key": "glow", "label": "Bloom", "group": "Effects",
		"choices": [false, true]},
	{"key": "shadows", "label": "Shadows", "group": "Effects",
		"choices": [false, true]},
	{"key": "vfx_lights", "label": "Spell lighting", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "spell_flash", "label": "Spell flashes", "group": "Effects",
		"choices": ["rect", "exposure"], "names": ["Faithful", "Ascension"]},
	{"key": "lightning_afterimage", "label": "Lightning afterimage", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "rite_vfx", "label": "Reincarnation rite", "group": "Effects",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "death_vfx", "label": "Death and spirit", "group": "Effects",
		"choices": ["spirit", "light", "original"], "names": ["Spirit", "Light only", "Faithful"]},
	{"key": "death_clips", "label": "Deaths", "group": "Effects",
		"choices": ["varied", "single"], "names": ["By cause, varied", "One fall"]},
	{"key": "firestorm_detail", "label": "Firestorm smoke and crowns", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "refract_ring", "label": "Shock ring refraction", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "cast_lightning", "label": "Shaman cast lightning", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "vfx_kit", "label": "Spell effect budget and LOD", "group": "Effects",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "camera_impulse", "label": "Impact camera shake", "group": "Interface",
		"choices": ["off", "reduced", "full"], "names": ["Off", "Reduced", "Full"]},
	{"key": "blast_vfx", "label": "Blast spell", "group": "Spells",
		"choices": ["particles", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "lightning_vfx", "label": "Lightning spell", "group": "Spells",
		"choices": ["storm", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "lightning_stroke", "label": "Lightning stroke", "group": "Spells",
		"choices": ["flat", "soft"], "names": ["Faithful", "Ascension"]},
	{"key": "spell_shot_vfx", "label": "Spell shot", "group": "Spells",
		"choices": ["motes", "sparkle", "original"], "names": ["Ascension", "Sparkle", "Faithful"]},
	{"key": "sparkle_plus", "label": "Sparkle extras", "group": "Spells",
		"choices": ["off", "glow", "light", "character", "burst", "all"],
		"names": ["Off", "Glow", "Light", "Character", "Burst", "All"]},
	{"key": "firestorm_vfx", "label": "Firestorm spell", "group": "Spells",
		"choices": ["skyfire", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "volcano_vfx", "label": "Volcano spell", "group": "Spells",
		"choices": ["flow", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "building_fire_vfx", "label": "Burning buildings", "group": "Effects",
		"choices": ["original", "volume"],
		"names": ["Faithful", "Ascension"]},
	{"key": "person_fire_vfx", "label": "Burning people", "group": "Effects",
		"choices": ["original", "volume"],
		"names": ["Faithful", "Ascension"]},
	{"key": "chimney_smoke", "label": "Chimney smoke", "group": "Effects",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "ruin_smoke", "label": "Ruin smoke", "group": "Effects",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "debris_style", "label": "Debris", "group": "Effects",
		"choices": ["chunks", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "model_shade", "label": "Model shading", "group": "Models",
		"choices": ["d3d", "ascension"], "names": ["Faithful", "Ascension"]},
	{"key": "unit_rim", "label": "Tribe rim on people", "group": "Interface",
		"choices": ["off", "tribe"], "names": ["Off", "On"]},
	{"key": "unit_outline", "label": "High-visibility outline", "group": "Interface",
		"choices": ["off", "on"], "names": ["Off", "On"]},
	{"key": "panel_fire_vfx", "label": "Braziers and temple fires", "group": "Effects",
		"choices": ["original", "volume"],
		"names": ["Faithful", "Ascension"]},
	{"key": "tornado_vfx", "label": "Tornado spell", "group": "Spells",
		"choices": ["storm", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "spell_clouds", "label": "Spell clouds", "group": "Effects",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "thunder_clouds", "label": "Thunderstorm clouds", "group": "Effects",
		"choices": ["tower", "deck"], "names": ["Tower", "Deck"]},
	{"key": "swarm_vfx", "label": "Swarm spell", "group": "Spells",
		"choices": ["cloud", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "earthquake_vfx", "label": "Earthquake spell", "group": "Spells",
		"choices": ["rift", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "erosion_vfx", "label": "Erosion spell", "group": "Spells",
		"choices": ["torrent", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "flatten_vfx", "label": "Flatten spell", "group": "Spells",
		"choices": ["press", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "landbridge_vfx", "label": "Land Bridge spell", "group": "Spells",
		"choices": ["earthworks", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "swamp_vfx", "label": "Swamp spell", "group": "Spells",
		"choices": ["murky", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "invisibility_vfx", "label": "Invisibility spell", "group": "Spells",
		"choices": ["shimmer", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "shield_vfx", "label": "Magical Shield spell", "group": "Spells",
		"choices": ["rings", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "bloodlust_vfx", "label": "Bloodlust spell", "group": "Spells",
		"choices": ["rage", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "hypnotism_vfx", "label": "Hypnotism spell", "group": "Spells",
		"choices": ["stars", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "convert_vfx", "label": "Convert spell", "group": "Spells",
		"choices": ["radiant", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "teleport_vfx", "label": "Teleport spell", "group": "Spells",
		"choices": ["beam", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "ghost_army_vfx", "label": "Ghost Army spell", "group": "Spells",
		"choices": ["spectral", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "angel_vfx", "label": "Angel of Death", "group": "Spells",
		"choices": ["harbinger", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "armageddon_vfx", "label": "Armageddon spell", "group": "Spells",
		"choices": ["apocalypse", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "sky_style", "label": "Sky style", "group": "Sky",
		"choices": ["original", "sun"], "names": ["Faithful", "Ascension"]},
	{"key": "cloud_style", "label": "Clouds", "group": "Sky",
		"choices": ["original", "lit"], "names": ["Faithful", "Ascension"]},
	{"key": "region_fill", "label": "Fill the window", "group": "Interface",
		"choices": [false, true]},
	{"key": "popup_scale", "label": "Popup size", "group": "Interface",
		"choices": [1.0, 0.0], "names": ["1:1", "Scaled"]},
	{"key": "menu_scale", "label": "Menu size", "group": "Interface",
		"choices": [1.0, 0.0], "names": ["1:1", "Scaled"]},
	{"key": "title_smooth", "label": "Title smoothing", "group": "Interface",
		"choices": [false, true]},
	{"key": "panel_glyphs", "label": "Panel glyphs", "group": "Interface",
		"choices": ["engine", "visible"], "names": ["Engine", "Centred"]},
	{"key": "panel_icon_scale", "label": "Panel icon size", "group": "Interface",
		"choices": ["fit", "width"], "names": ["Ascension", "Faithful"]},
	{"key": "hover_bracket", "label": "Hover bracket", "group": "Interface",
		"choices": ["fixed", "scaled"], "names": ["Faithful", "Ascension"]},
	{"key": "sky_marquee", "label": "Sky drag box", "group": "Interface",
		"choices": ["off", "on"], "names": ["Faithful", "Ascension"]},
	{"key": "health_bar_px", "label": "Health bar size", "group": "Interface",
		"choices": ["fixed", "scaled"], "names": ["Faithful", "Ascension"]},
	{"key": "hover_rim_px", "label": "Hover rim size", "group": "Interface",
		"choices": ["fixed", "scaled"], "names": ["Faithful", "Ascension"]},
	{"key": "cursor_art", "label": "Cursors", "group": "Interface",
		"choices": ["upscaled", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "drag_region", "label": "Drag region", "group": "Interface",
		"choices": ["band", "cells"], "names": ["Faithful", "Cells"]},
	{"key": "drag_style", "label": "Drag band", "group": "Interface",
		"choices": ["original", "glow"], "names": ["Faithful", "Ascension"]},
	{"key": "drag_fill", "label": "Drag fill", "group": "Interface",
		"choices": ["mesh", "shader"], "names": ["Faithful", "Smooth"]},
	{"key": "drag_beam", "label": "Drag light", "group": "Interface",
		"choices": ["kite", "shaft", "none"], "names": ["Faithful", "God ray", "Off"]},
	{"key": "overview_build", "label": "Planet overview", "group": "Interface",
		"choices": ["d3d", "poptb"],
		"names": ["Direct3D", "Software"]},
	{"key": "planet_screen", "label": "Solar system", "group": "Interface",
		"choices": ["ascension", "original"], "names": ["Ascension", "Faithful"]},
	{"key": "solar_sun", "label": "Solar sun", "group": "Interface",
		"choices": ["fiery", "plasma"], "names": ["Fiery", "Plasma"]},
	{"key": "solar_sky", "label": "Solar backdrop", "group": "Interface",
		"choices": ["cool", "nebula"], "names": ["Cool", "Nebula"]},
	{"key": "solar_planets", "label": "Solar planets", "group": "Interface",
		"choices": ["map", "terrain"], "names": ["Ascension", "Faithful"]},
	# uw_solar_layout has no row (2026-12-06): "chapters" (4-3-2-3) is fixed;
	# the alternatives stay reachable with --gfx uw_solar_layout=.
]


# What each row does, shown under the list on the Ascension page for the
# hovered or selected row (ui/PauseMenu.gd). One line per ROWS key; the suite
# holds the two to each other. Plain words for a player, not for a decoder.
const DESC := {
	"cursor_art": "The mouse pointer and its action and spell glyphs. Ascension uses a smooth 4x upscale of the original art at the same size.",
	"terrain_quality": "Faithful draws the original ground exactly. Ascension smooths its dithered colour banding and uses upscaled rock on steep slopes.",
	"water_style": "Ascension keeps the original sea colour and adds wave shading, a soft glint, sky tint and foam.",
	"coast_style": "Ascension lays a smooth beach with a wet-sand strip at the waterline instead of the stepped cell edge.",
	"ground_scatter": "Grass tufts, flowers, pebbles and twigs on the ground, drawn at the two closest zooms.",
	"coast_rag": "Bites coves and islets into the waterline. Needs the Ascension Coast and Water.",
	"ground_cavity": "Hollows are shaded darker and ridges lighter, so the shape of the land reads at a glance.",
	"ground_moisture": "On grass, hollows look a little lusher and ridges a little drier.",
	"worn_paths": "Ground people keep crossing wears to soil and grows back over time. Purely visual.",
	"disturbed_earth": "Land that was just raised or lowered shows freshly turned soil, which settles back.",
	"ground_scars": "Fire spells leave soot and embers, a Thunderstorm leaves wet ground. The marks fade.",
	"ground_macro": "Slow lush and dry patches over tens of cells, so a big meadow is not one flat green.",
	"ground_edges": "Grass ends in a ragged fringe against bare soil instead of a soft blend.",
	"cloud_shadows": "Soft cloud shadows drift over the land and sea.",
	"ground_contact": "Soil patches and soft shade under buildings, trees and stones, so they sit in the ground.",
	"ground_shade": "Faithful is the original baked light. Ascension adds the same distance haze the models have, so ground and models fade together.",
	"ground_material": "Grass, soil, sand and snow detail layers, visible only at the closest zooms.",
	"rock_blend": "Bare stone on steep slopes. The original has no stone overlay; its slopes take their colour from the ground ramp alone.",
	"hut_model": "Every building drawn as a new 3D model in tribe colours, with construction and damage stages.",
	"guardpost_model": "Ascension is a bonfire burning low in the pit. Faithful is the original Guard Post.",
	"tower_lookout": "Ascension is the remade guard tower with open lookout windows. Only with Ascension buildings.",
	"unit_model": "People drawn as animated 3D models instead of the original flat sprites. The game itself is unchanged.",
	"carry_bundle": "The wood a 3D brave carries: a bound timber bundle, or three plain sticks.",
	"tree_model": "Trees drawn as new 3D models with the same size and footprint as the originals.",
	"monument_model": "Stone heads, the Vault of Knowledge, totems, gates, the windmill and more as new 3D models.",
	"boat_model": "Boats drawn as a new 3D model with the same size and sail colours per tribe.",
	"balloon_model": "Balloons drawn as a new 3D model with the same size and envelope colours per tribe.",
	"woodpile_model": "A wood pile as a 3D crib of stacked log rows, one or two layers by its wood, instead of a small sprite.",
	"fireball_flinch": "A warrior or preacher hurt but not killed by a fireball plays a flinch. The original shows nothing.",
	"creature_model": "The Angel of Death and the eagle as new 3D models.",
	"talon_model": "The reincarnation stone. Per tribe gives each tribe its own design, set below. Any other choice uses one design for all.",
	"talon_blue": "The stone design for the blue tribe when Reincarnation stones is Per tribe.",
	"talon_red": "The stone design for the red tribe when Reincarnation stones is Per tribe.",
	"talon_yellow": "The stone design for the yellow tribe when Reincarnation stones is Per tribe.",
	"talon_green": "The stone design for the green tribe when Reincarnation stones is Per tribe.",
	"msaa": "Smooths the jagged edges of models and terrain. Higher costs more.",
	"render_cap": "On very large or Retina windows, Capped draws the 3D view at a lower resolution and upscales it. The interface stays sharp.",
	"draw_cap": "How fast frame-driven animations run: fires, sparkles, flybys. The original runs them at 40. Game speed never changes.",
	"flyby_smooth": "The level flyby moves its camera 24 times a second. On smooths between the steps.",
	"ssao": "Darkens creases and the ground under objects.",
	"glow": "A subtle glow on bright things such as snow, sparks and highlights.",
	"shadows": "Buildings, trees and people cast shadows on the ground.",
	"vfx_lights": "Spells light up the ground, buildings and people around them.",
	"spell_flash": "How Lightning, Meteor and Sacrifice flash the screen: a white rectangle, or a brightness spike.",
	"lightning_afterimage": "The shape of a lightning bolt lingers for a moment as it fades.",
	"rite_vfx": "The reincarnation rite: Ascension adds a glowing ring and rising light at the stones.",
	"death_vfx": "What rises from a dead 3D person: a spirit with light, just the light, or the original soul sprite.",
	"death_clips": "Death animations chosen by how the person died, with random falls for the rest. One fall uses a single animation.",
	"firestorm_detail": "Extra smoke and splashes of fire where a Firestorm lands. Needs the Ascension Firestorm.",
	"refract_ring": "A heat-ripple distortion rides the shock rings of Blast and similar spells. Costly to draw.",
	"cast_lightning": "A 3D shaman crackles with purple lightning when casting, as the original sprites do.",
	"vfx_kit": "Performance: reuses effect pieces, sheds minor detail when busy and simplifies effects at far zooms.",
	"camera_impulse": "A camera shake for big impacts such as Volcano, Earthquake and Meteor.",
	"blast_vfx": "How the Blast spell looks. Only the picture changes, never what the spell does.",
	"lightning_vfx": "Ascension turns a Lightning cast into a storm: darker sky, a flash and a scorch.",
	"lightning_stroke": "How a bolt is drawn: the original flat white stroke, or a soft glowing one.",
	"spell_shot_vfx": "The bolt from the shaman to the target: glowing motes, sparkles, or the original dotted line.",
	"sparkle_plus": "Extras for the Sparkle spell shot: glow, light, a character, a burst, or all. Only with Spell shot set to Sparkle.",
	"firestorm_vfx": "Ascension rains fire from the sky. Only the picture changes.",
	"volcano_vfx": "Ascension sends glowing lava down the new cone. Only the picture changes.",
	"building_fire_vfx": "A burning building: the original fire sprites, or a 3D blaze with a smoke column, embers and charring.",
	"person_fire_vfx": "A burning person: the original sprite, or 3D flames on the body with embers and a smoke trail.",
	"chimney_smoke": "Smoke from the chimney of a lived-in hut: the original sprite puffs, or thin wisps that rise and drift with the wind, thicker the fuller the hut.",
	"ruin_smoke": "Smoke over a burnt-out building: the original sprite column, or the dark billowing smoke of a burning building that slowly thins away.",
	"debris_style": "What a shattered building throws: the flat polygons of the original model, or chunks of the new building with dust, splinters and pieces that fade where they land. The pieces fly exactly the same either way.",
	"model_shade": "How 3D models are lit. Faithful copies the original Direct3D renderer, where far models go black. Ascension matches the ground and people.",
	"unit_rim": "An outline in the tribe colour round each person, to tell tribes apart at a distance.",
	"unit_outline": "A bold outline in the tribe colour round every person, for easier reading at a distance or with poor eyesight.",
	"panel_fire_vfx": "Fires on braziers, temples and firewarrior huts: the original pixel art, or 3D flames.",
	"tornado_vfx": "How the Tornado spell looks. Only the picture changes.",
	"spell_clouds": "Spell clouds as soft puffs that gather, churn and disperse, lit by lightning.",
	"thunder_clouds": "Cloud design for our Thunderstorm spell: a towering anvil, or flat overcast.",
	"swarm_vfx": "Ascension draws a cloud of insects. Only the picture changes.",
	"earthquake_vfx": "Ascension opens a glowing rift. Only the picture changes.",
	"erosion_vfx": "Ascension draws a torrent of water. Only the picture changes.",
	"flatten_vfx": "How the Flatten spell looks. Only the picture changes.",
	"landbridge_vfx": "How the Land Bridge spell looks. Only the picture changes.",
	"swamp_vfx": "Ascension draws a murky swamp. Only the picture changes.",
	"invisibility_vfx": "Ascension draws a shimmer. Only the picture changes.",
	"shield_vfx": "Ascension draws rings of light round the shielded people. Only the picture changes.",
	"bloodlust_vfx": "Ascension draws a red aura. Only the picture changes.",
	"hypnotism_vfx": "Ascension draws circling stars. Only the picture changes.",
	"convert_vfx": "Ascension keeps the original sparkle ring and adds light. Only the picture changes.",
	"teleport_vfx": "Ascension draws a beam of light. Only the picture changes.",
	"ghost_army_vfx": "Ascension adds a ring and beam of light under the ghost soldiers. Only the picture changes.",
	"angel_vfx": "Ascension wraps the Angel of Death in a dark shroud. Only the picture changes.",
	"armageddon_vfx": "Ascension turns the sky dark red. Only the picture changes.",
	"sky_style": "Ascension adds a warm glow round the sun to the original sky.",
	"cloud_style": "Ascension draws sunlit cumulus clouds instead of the original cloud sheets.",
	"region_fill": "The zoomed-out views draw a circle of land. On grows it to fill a large window, so no stepped edge shows.",
	"popup_scale": "The size of the info popups. At 1:1 they are tiny on a high-resolution screen.",
	"menu_scale": "The size of the pause menu text. 1:1 is the original size.",
	"title_smooth": "Smooths the 640x480 front end when it is scaled up, instead of hard pixels.",
	"panel_glyphs": "The small globe icon on the side panel: the original slightly off-centre spot, or centred.",
	"panel_icon_scale": "Spell and building icons and the shaman portrait on the side panel. Ascension keeps their shape and size inside their tiles on any screen shape.",
	"hover_bracket": "The corner marks round the person under the pointer. Ascension scales them with the person.",
	"sky_marquee": "A drag that starts on the sky. Ascension draws a selection box on screen; the original has no screen box.",
	"health_bar_px": "The health bar over a hurt follower. Faithful is the plain 6 x 26 pixels of the original at any screen size; Ascension scales it with the person.",
	"hover_rim_px": "The pale rim round a hovered model. Faithful is the plain pixels of the original at any screen size; Ascension thickens it on tall screens.",
	"drag_region": "Cells draws a drag-select area as whole rounded cells, like a building plot.",
	"drag_style": "A pool of light that fades out at its edge, and a glow under each follower the drag would select.",
	"drag_fill": "The original band (Faithful look) is built from triangles and drops any that face away from the camera, which leaves gaps on steep slopes. Smooth fills the whole rectangle.",
	"drag_beam": "The light the sky drops onto a drag-select area: the original kite, a god ray, or none.",
	"overview_build": "Which of the two original renderers the in-game globe view copies.",
	"planet_screen": "The solar system between levels: Ascension builds each planet from its own map.",
	"solar_sun": "The sun in the Ascension solar system.",
	"solar_sky": "The backdrop behind the Ascension solar system.",
	"solar_planets": "Ascension shows the level map of each planet. Faithful uses the shared Earth-like art.",
}


static func desc_for(key: String) -> String:
	return String(DESC.get(key, ""))

# The master row's three states, in cycle order, as the row shows them.
const MASTER_STATES := ["ascension", "faithful", "custom"]
const MASTER_NAMES := {"ascension": "Ascension", "faithful": "Faithful",
	"custom": "Custom"}


# The groups that have at least one row, in GROUPS order, behind "Display".
static func groups_present() -> Array:
	var out: Array = [DISPLAY]
	for g in GROUPS:
		if not rows_in(g).is_empty():
			out.append(g)
	return out


static func rows_in(group: String) -> Array:
	var out: Array = []
	for r in ROWS:
		if String(r["group"]) == group:
			out.append(r)
	return out


static func row_for(key: String) -> Dictionary:
	for r in ROWS:
		if String(r["key"]) == key:
			return r
	return {}


# Index of `v` among the row's choices; -1 when it holds none of them (a value
# set by --gfx or an old config: shown as the first choice's neighbour, the
# next step then lands on a listed one).
static func choice_index(row: Dictionary, v) -> int:
	var ch: Array = row["choices"]
	for i in range(ch.size()):
		if typeof(ch[i]) == typeof(v) and ch[i] == v:
			return i
		if typeof(v) in [TYPE_FLOAT, TYPE_INT] and typeof(ch[i]) in [TYPE_FLOAT, TYPE_INT] \
				and is_equal_approx(float(ch[i]), float(v)):
			return i
	return -1


static func choice_name(row: Dictionary, v) -> String:
	var i := choice_index(row, v)
	var ch: Array = row["choices"]
	if i < 0:
		return str(v)
	if row.has("names"):
		return String((row["names"] as Array)[i])
	if typeof(ch[i]) == TYPE_BOOL:
		return "On" if bool(ch[i]) else "Off"
	return str(ch[i])


# The value after (action 1 / 2) or before (action 3) `v`, wrapping.
static func step(row: Dictionary, v, action := 1):
	var ch: Array = row["choices"]
	var i := choice_index(row, v)
	if i < 0:
		return ch[0]
	return ch[posmod(i + (1 if action == 1 or action == 2 else -1), ch.size())]


# The master row after one activation from `state` (action 1/2 forward, 3
# back), skipping Custom when none is stashed (`has_custom`) and the player is
# not standing on one.
static func next_master(state: String, has_custom: bool, action := 1) -> String:
	var order: Array = MASTER_STATES.duplicate()
	if not has_custom and state != "custom":
		order.erase("custom")
	var i := order.find(state)
	if i < 0:
		i = 0
	return String(order[posmod(i + (1 if action == 1 or action == 2 else -1), order.size())])
