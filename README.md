# WSE2 Shader Patch

The shader sources WSE2 builds its effects from, for the three modules it supports: stock
Warband, Napoleonic Wars and Viking Conquest.

Each is the module's own retail source with WSE2's additions written into it, plus the depth
pre-pass and the post processing. A WSE2 release ships the compiled results; this repository
is where they come from, so a release asset can be checked against the source it claims to be
built from.

Nothing here replaces a file the game or a module shipped. The effects are built under names
of WSE2's own - `mb_wse2_3_0.fxo`, `mb_wse2_2a.fxo`, `mb_wse2_2b.fxo`, `earlyz_wse2.fxo` -
and the engine prefers them on its own.

## What the shaders add

**All of it is on by default.** A player who never opens an ini gets every row below. The
keys live in `rgl_config.ini`, in the `Graphics`, `Flora`, `PostFx` and `Campaign`
sections, and WSE2 writes the whole list there when the game exits - so after one run the
file holds every key it knows, at the value it is using.

Three kinds of exception are off until asked for: alpha to coverage, which does nothing
without multisampling; the height fog, which a module seeds from a script operation; and the
debug views, one per feature, which draw that feature alone so its shape can be judged apart
from the frame it sits in.

What IS neutral by default is the value each parameter declares in the SHADER - zero, false,
or the retail expression - because that is what an engine which has never heard of the name
leaves behind. So these sources in an older WSE2, or a feature carried only half way into a
module's own effect, draw the retail picture rather than a broken one.

Unless a row says otherwise it needs the shader model 3 build, which is what
`EffectShaderModel = 0` takes wherever the hardware allows it.

A dash is not an omission. Each one is a decision, and the notes under each table say whose.

### Light and surface

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| The sky as ambient light - a cube baked from the scene's own dome, projected onto nine harmonics | yes | yes | yes |
| The sky as a highlight, so mail and silk under cloud stop reading as painted cloth | yes | yes | yes |
| The sky reflected on polished metal, rebalanced by fresnel | yes | yes | yes |
| Directional ambient: the hemisphere leans to the sky, takes the fog's hue at the horizon and brightens around the sun | yes | yes | yes |
| Specular fresnel | yes | yes | yes |
| Soft shadows with the kernel set in metres | yes | yes | yes |
| Ten simultaneous point lights instead of four, with a window falloff so a lamp fades out instead of switching off | yes | yes | yes |
| Interior lamps worked out per pixel, seven slots instead of three | yes | - | yes |
| The strongest lamp live on a statically lit mesh, in tangent space, instead of the baked channel | yes | - | yes |
| A lamp's highlight on a weapon, on hair and on skin | yes | - | yes |
| The vertex lighting ceiling raised from one to two, so lamps past the fourth still reach the frame | yes | n/a | yes |

Directional ambient also carries the fix for a retail bug: the hemisphere's axis was nailed to
the surface instead of the sky, with the author's own `STR_TEMP!?` left beside it. Turning the
key off is retail to the bit, bug included.

Napoleonic Wars has no lamp rows because the module commented its own point light channel out
of its shaders and cut the baked lamp input from its structures. That is the module's decision
and nothing here reinstates it.

### Water

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| Waves, with the calmness of each body of water measured by the engine and baked | yes | - | - |
| Surf at the water's edge, drawn from the depth of the water in front of the pixel | yes | yes | yes |
| The sun's own glint on the water, and shadowed - it goes out behind a wall | yes | yes | yes |
| Rain stippling the surface, drifting the way the weather is going | yes | yes | yes |
| Light absorbed by the water it passes through, per channel, by Beer's law | yes | yes | yes |
| An underwater fog that is a transmittance rather than a tint | yes | yes | yes |
| Weather direction, so wind, waves and rain agree with each other | yes | yes | yes |

Both modules drive their own waves from their module system - Viking Conquest animates floating
ships against its wave expression - so WSE2's waves are deliberately not ported into them.
Everything that reads the water without moving it is.

Viking Conquest has four waters and they are all covered: the scene's rivers and ponds, the sea
beyond the border, the water props, and its own surf shader left as the module wrote it.

### Foliage

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| Wind in two terms that preserve the length of a stem, so a plant bends rather than stretches | yes | - | - |
| Light through a leaf, and a gradient from the crown of a plant down to its foot | yes | yes | yes |
| A named cut-out threshold, alpha to coverage, edge sharpening, and the DXT1 premultiply undone | yes | yes | yes |
| Foliage written into the depth texture in the pose the frame draws it in | yes | yes | yes |
| Grass drawn as far as the player asks for, fading out at that distance rather than ending | yes | yes | yes |

Both modules have wind of their own, driven by their weather scripts, so WSE2's is not ported
into them. The depth pre-pass row is what makes that safe: each module's `earlyz_wse2.fx`
carries **that module's own** wind expressions, copied from its own source, so the silhouette
written into the depth texture matches the plant drawn in the frame.

### Characters

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| Blood as decals in the skeleton's bind pose, four per mesh, from an atlas the engine generates | yes | yes | yes |
| Hair that swings, the ends only | yes | yes | own |

Viking Conquest sways its hair itself - that is where the recipe came from - so ours beside
theirs would be a second source of displacement on one mesh.

### The world map

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| Relief shading that follows the hour instead of the hour the map was built at | yes | yes | yes |

### Everywhere

| | Native | NW | VC |
| --- | :-: | :-: | :-: |
| The whole effect built at shader model 3 as well, from one source | yes | yes | yes |
| Fog and the colour clamp written out, which shader model 3 has no fixed function stage for | yes | yes | yes |
| Height fog - air that thickens towards the ground, set per scene from a script operation | yes | yes | yes |
| A ceiling on the share of the sun flare's glow a surface in front of it may take | yes | yes | yes |

The height fog is a SCENE feature and the world map is deliberately left out of it: the map's
heights are single digit map units and any threshold meant for a scene in metres would swamp
it, so the engine sends the map a zero and no shader there has to know which caller it is
serving.

Some of these work on the shader model 2 build too. A feature a module can reach from a
script operation must not exist in only one of them, and the rest are there because they
FIT - which was settled by compiling each one with its guard off and reading what fxc said,
not by eye. The list, declaration and readers both: the grass draw distance, the height fog,
the ten lights with their indirection and window falloff, the named cut-out threshold, the
hair sway (Native and Napoleonic Wars), the sun flare ceiling, the world map's relief
shading, the flora's directional light and the water's absorption.

Everything else is shader model 3, and the compiler's numbers say why rather than a
judgement: the specular fresnel, the cheapest thing in the lit family, comes to 70
arithmetic slots of the 64 `ps_2_0` allows, so the whole of that family is closed - the sky
cube and its highlight, the directional ambient, the soft shadows, the blood, the lamp
highlights. The rain ripples come to 73, which says the water pixel shader has about five
slots spare and no more. Two others are shut by the instruction set rather than the budget:
the cube's reflection needs a sample at an explicit mip level, which `ps_2_0` has not got,
and the cut-out's edge sharpening needs a gradient, which only `ps_2_a` and `ps_2_b` have -
and a feature living in one of the two model 2 profiles is exactly the trap this project
keeps finding in itself.

### The post processing

One file, `postFX_WSE2.fx`, and it reaches **every** module: the engine appends the include to
whatever `PostFx.fx` it loads. Screen space ambient occlusion, twilight shafts with the air
between, and two kinds of antialiasing - FXAA and SMAA - with the debug views that go with
all of them. The retail chain has none of these; it reaches them by including this file.

These three are the exception to the paragraph at the top: the occlusion, the shafts and SMAA
are **off** by default - `iSsao`, `bGodRays` and `iSmaa` in the `PostFx` section - because
they cost a frame rather than a few instructions, and the graphics options turn them on.

A module that ships its own `PostFx.fx` gets the include appended to that one, so all of it is
available there too.

### The pairing table

The repository's oldest job, and still one of them. WSE2 can draw a mesh with the skinning or
non-skinning counterpart of its shader, whichever the mesh's bone weights call for; ten lines
of that table depend on five techniques no stock effect declares -
`face_shader_skin_high`, `faceshader_skin_high_specular`, `faceshader_skin_simple`,
`simple_shading_with_skin`, `simple_shading_no_filter_with_skin`. The builds here add them.

Napoleonic Wars brings its own table, `wse2_shaders.ini` in its folder, because it added a
whole layer of skinning shaders the shipped one knows nothing about - 79 pairs against 58.
Viking Conquest needs none: the shipped table is already correct for it, character for
character.

## For module authors

**If your module uses the stock shaders** - no file of its own named `mb.fx`, `mb_2a.fxo` or
`mb_2b.fxo` in its folder - there is nothing to do. WSE2 loads its own effect and everything in
the tables above is available to your module out of the box.

**If your module is built on Napoleonic Wars' or Viking Conquest's shaders**, copy that
module's build into your own module folder:

    Modules\<your module>\mb_wse2_3_0.fxo
    Modules\<your module>\mb_wse2_2a.fxo
    Modules\<your module>\mb_wse2_2b.fxo
    Modules\<your module>\earlyz_wse2.fxo

and, if you are built on Napoleonic Wars, its `wse2_shaders.ini` beside them. Take all of them
from the same folder: the depth pre-pass and the frame have to agree about where a leaf is, and
a mismatched pair is worse than neither.

This only holds if your shaders really are that module's. If you changed its source - added a
technique, edited one - the build here does not know about your change, and an unresolved
technique falls back to technique 0, which renders as corruption rather than as an error.

**If your module ships shaders of its own**, nothing here will load: the engine stops at your
effect and never looks further, which is deliberate - handing your materials someone else's
effect would lose every technique you added. To get any of the features above you port them
into your own source yourself. The three sources here are the worked examples, and the
differences between them are the useful part: Native is the full set, and each module folder
shows the same feature written against a source that had other ideas - different registers
free, different structures, a wave of its own.

The engine asks the effect what it declares and silently does without whatever is missing, so
you can port one feature or twenty, in any order. A parameter the effect does not declare is
answered with a null handle, the engine skips it, and the shader keeps the picture it had.

Three things are worth knowing before you start:

- **Check a name against your own source before you add it.** Everything WSE2 adds is called
  `vWse2*`, `bWse2*`, `fWse2*` or is a name the retail source already had, and the reason is
  that a module effect wins the lookup: if you use a name for something of your own, the engine
  will overwrite it every frame.
- **Anything that moves a vertex needs a depth twin.** If one of your vertex shaders displaces
  a vertex - wind, a flag, a sail - put a technique named `earlyz_<your technique>` in your own
  `earlyZ.fxo` that moves it by the same expression. Without it the frame and the depth texture
  disagree and everything reading the depth draws the silhouette in the wrong place. WSE2 keeps
  a record that reads the clock and has no twin out of the pass altogether, which is the safer
  of the two wrongs but still a loss.
- **Shader model 2 is nearly full.** The retail `ps_2_0` shaders sit at 61-63 of 64 arithmetic
  slots in all three sources, which is why almost everything here is written behind
  `#if defined (SHADER_MODEL_3)`.

## How the engine chooses the effect

Asked first is whether the module ships an effect at all; when it does, nothing below the
module folder is considered.

    1. <module>\mb_wse2_3_0|2a|2b.fxo   a build made from that module's source
    2. <module>\mb.fx                  the module's own, source or compiled
    3. <module>\mb_2a|2b.fxo           the module's own - and the search stops here
    4. mb_wse2_3_0|2a|2b.fxo           what WSE2 ships
    5. mb_2a|2b.fxo                    what the game shipped

Steps 1 and 4 are a list of profiles tried in order within that one folder, not a single name:
`mb_wse2_3_0.fxo` where the hardware runs shader model 3, then the `2a`/`2b` build chosen by
pixel shader profile. A folder holding only the shader model 2 pair is served from it rather
than falling through.

`mb.fx` counts as the module's own effect whether it holds source or a compiled effect:
`D3DXCreateEffectFromFile` takes either, and Viking Conquest ships a compiled one under that
name.

In the `Graphics` section of `rgl_config.ini`:

- `bUseWSE2Effect = 0` drops steps 1 and 4, which is how a build predating all of this behaved.
- `EffectShaderModel` picks the profile: `0` lets the hardware decide and prefers the shader
  model 3 build, `2` keeps to the `2a`/`2b` pair, `3` insists on shader model 3 and reports a
  failure instead of falling back quietly - which is what tells a shader problem apart from the
  profile it was built at. **The default is 0.**

## The depth pre-pass, `earlyz_wse2.fxo`

Warband draws a depth-only pass before the scene and keeps the result as a texture; the ambient
occlusion, the sun shafts, the depth of field, the water's soft edge and the surf all read it.
That pass has its own effect, and TaleWorlds never published its source - `earlyz_wse2.fx` here
is written from a disassembly of the shipped one and behaves identically, bar the additions.

The additions are the wind and the twins. A plant written into the depth texture in its resting
pose and drawn swaying has a silhouette that lags behind it, so each source here carries its own
module's wind expressions, copied from that module's `mbsrc.fx`, and an `earlyz_<technique>`
twin for every record that moves - counted from the files themselves: Native four,
Napoleonic Wars thirty, Viking Conquest seventeen. Change a wind expression in one file and
the other has to follow.

The search mirrors the one above, with one difference in order:

    1. <module>\earlyZ.fxo      the module's own - and the search stops here
    2. <module>\earlyz_wse2.fxo a build made for that module
    3. earlyz_wse2.fxo          what WSE2 ships
    4. earlyZ.fxo               what the game shipped

A module's own file wins outright here, where for the main effect ours wins inside the module's
folder. The reason is what each file is: a `mb_wse2_*` in a module folder is built from that
module's own source and adds techniques without losing any, while an `earlyZ.fxo` found there
is the module's own work and may hold techniques nothing else knows about. `bUseWSE2Effect`
governs both effects together - the depth pass and the frame have to agree about where the
leaves are.

On the default settings the pre-pass is not drawn at all: the depth is taken from the frame
itself in one resolve, which has no second set of shaders to disagree with. It comes back when
multisampling is on, and the twins with it.

## Checking that it took

In `rgl_log.txt`:

    EFFECT file=mb_wse2_3_0.fxo

That line names the effect the search settled on, so it says which of the five steps won. A
bare `mb_2a.fxo` means no WSE2 effect was found at all.

    EARLYZ file=earlyz_wse2.fxo
    EARLYZ twins=earlyz_flora,earlyz_grass,...

The twins are listed because a misspelt one is otherwise silent. A line reading
`EARLYZ held out technique=...` means a record that moves has no twin and was kept out of the
depth texture - for the three modules here it should never appear.

    SHADER PAIRS file=... accepted=58 rejected=0 unavailable=0

`unavailable` counts pairs whose technique the loaded effect does not declare, and drops to
zero once the right build is in place. `rejected` means a line that disagrees with the
resources, and should be zero either way.

    FOAM tile file=...
    BLOOD atlas file=...

Named only when a module supplies its own `wse2_foam.dds` or `wse2_blood_splats.dds` in its
`Textures` folder; otherwise the engine generates both and says nothing.

## Building from source

Each folder holds the shader source its build came from and a `compile_fx.bat` with the flags
that target needs - they differ, and the comments in each say why. `fxc.exe` and
`D3Dcompiler_47.dll` are in the repository root, so a checkout rebuilds without anything else
installed. Each script builds all three profiles plus that target's depth pre-pass.

The compile profiles are named in the source by the job they do - `VS_PROFILE`,
`VS_PROFILE_EXT`, `PS_PROFILE`, `PS_PROFILE_EXT`, `PS_PROFILE_HIGH` - rather than by a version,
so one source yields both shader models. Building with `/D SHADER_MODEL_3` collapses all five
onto `vs_3_0`/`ps_3_0`; without it they expand to exactly the profiles the retail source used.

The builds are reproducible: running `compile_fx.bat` on an unchanged source produces an effect
byte for byte identical to the one published.

## Layout

    mbsrc.fx                     retail Warband shader source, with WSE2's additions
    earlyz_wse2.fx               the depth pre-pass, rewritten from a disassembly
    compile_fx.bat               builds the three profiles and the pre-pass
    fx_configuration.h           sampler registers and defines, unchanged from the game
    fxc.exe, D3Dcompiler_47.dll  the shader compiler

    postFX.fx                    the post processing chain, compiled by the engine at startup
    postFX_WSE2.fx               what WSE2 adds to it: occlusion, sun shafts, FXAA, SMAA
    Fxaa3_11.h                   NVIDIA's FXAA, included by the above
    SMAA.hlsl                    the SMAA reference implementation, included by the above

    wse2_shaders.ini             the pairing table a WSE2 release ships
    wse2_shaders.brf             the shader records that go with it
    wse2_shaders.py              builds that .brf from the record layout

    Napoleonic Wars/             that module's source, build script, pairing table, postFX
    Viking Conquest/             that module's source, build script, postFX

The compiled effects are not in the repository; they are published as release assets.
