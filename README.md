# WSE2 Shader Patch

Rebuilt shader effects that make five of the shader pairs WSE2 ships actually usable.

WSE2 can draw a mesh with the skinning or non-skinning counterpart of its shader,
whichever the mesh's bone weights call for. A mesh carrying bone weights on a shader
that does not skin is skinned on the CPU every frame; a mesh with no bone weights on a
skinning shader pays 28 extra bytes per vertex and is barred from instancing and
dynamic batching. The table that drives this, and the shader records it needs, ship
with WSE2. Ten of its lines depend on five techniques no stock effect declares:

    face_shader_skin_high
    faceshader_skin_high_specular
    faceshader_skin_simple
    simple_shading_with_skin
    simple_shading_no_filter_with_skin

This repository supplies effects that add them. Nothing else changes: every build here
was checked name by name against the effect it replaces, and adds only those five plus
the vertex shader they share.

## Most people no longer need this

A current WSE2 carries these effects itself, as `mb_wse2_2a.fxo` and `mb_wse2_2b.fxo`
next to the executable, with per-module builds in `Modules\<module>`. The name belongs
to WSE2, so nothing the game or a module shipped is replaced and there is nothing to
install - the engine prefers its own effect on its own. Stock Warband, Napoleonic Wars,
Viking Conquest and every module without an effect of its own are covered out of the box.

What is left for this repository: **any other module that ships its own effect**. Those
need a build made from *their* source, which only their author can produce. See
Building from source.

## How the engine chooses

Asked first is whether the module ships an effect at all; when it does, nothing below
the module folder is considered. Handing a module's materials an effect built elsewhere
leaves every technique that module added unresolved, and an unresolved technique falls
back to technique 0 - which renders as corruption rather than as an error.

    1. <module>\mb_wse2_3_0|2a|2b.fxo   a build made from that module's source
    2. <module>\mb.fx                  the module's own, source or compiled
    3. <module>\mb_2a|2b.fxo           the module's own - and the search stops here
    4. mb_wse2_3_0|2a|2b.fxo           what WSE2 ships
    5. mb_2a|2b.fxo                    what the game shipped

Steps 1 and 4 are a list of profiles tried in order within that one folder, not a single
name: `mb_wse2_3_0.fxo` where the hardware runs shader model 3, then the `2a`/`2b` build
chosen by pixel shader profile. A folder holding only the shader model 2 pair is served
from it rather than falling through, which is the point of making it a list.

`mb.fx` counts as the module's own effect whether it holds source or a compiled effect:
`D3DXCreateEffectFromFile` takes either, and Viking Conquest ships a compiled one under
that name.

Setting `bUseWSE2Effect` to `false` in the `Graphics` section of `rgl_config.ini` drops
steps 1 and 4, which is how a build that predates all of this behaved. `EffectShaderModel`
in the same section picks which profile is taken instead of leaving it to the hardware: `2`
keeps to the `2a`/`2b` pair, `3` insists on the shader model 3 build and reports a failure
rather than quietly falling back, and `0` lets the hardware decide.

**The shader model 3 build is not the default yet.** It is the same source recompiled at
`vs_3_0`/`ps_3_0` with no change in logic, and it has not been held against the shader
model 2 image, so `EffectShaderModel` ships as `2`. One known difference already: Direct3D
9 does not apply fixed function fog with a `ps_3_0` pixel shader, so the shader model 3
build draws without distance fog until the fog blend moves into the shaders.

## The depth pre-pass, `earlyz_wse2.fxo`

A second effect, unrelated to the pairing table. Warband draws a depth-only pass before the
scene and keeps the result as a texture; the ambient occlusion, the sun shafts, the depth of
field and the water's soft edge all read it. That pass has its own effect, `earlyZ.fxo`, and
TaleWorlds never published its source - the pack that carried `mbsrc.fx` did not include it
and no module has ever shipped one, so only the compiled file exists. `earlyz_wse2.fx` here
is written from a disassembly of it and is meant to behave identically, bar one addition.

The addition is the wind. Once WSE2 let foliage into this pass, a bush was written into the
depth texture in its resting pose and drawn swaying, so its silhouette lagged behind it and
everything reading that texture found the leaves in the wrong place. The new technique sways
it with the same expression, fed the same numbers, as the main effect - which is why the two
sources live in one repository and build from one script. A term that differed would leave
the silhouette lagging differently, which is worse than not having it at all.

The search mirrors the one above, with one difference in order:

    1. <module>\earlyZ.fxo      the module's own - and the search stops here
    2. <module>\earlyz_wse2.fxo a build made for that module
    3. earlyz_wse2.fxo          what WSE2 ships
    4. earlyZ.fxo               what the game shipped

A module's own file wins outright here, where for the main effect ours wins inside the
module's folder. The reason is what each file is: a `mb_wse2_*` found in a module folder is
built from that module's own source and so adds techniques without losing any, while an
`earlyZ.fxo` found there is the module's own work and may hold techniques nothing else knows
about. `bUseWSE2Effect` governs both effects together - the depth pass and the frame have to
agree about where the leaves are.

In `rgl_log.txt`:

    EARLYZ file=earlyz_wse2.fxo

Only with `bDepthEffects` on; without it no depth pass is built and no effect is loaded.

## The post processing, `postFX_WSE2.fx`

A third piece, and the one that is not compiled here at all. Warband's post processing is
HLSL that the engine compiles at startup from a file beside the executable, so it ships as
source: `postFX.fx` is the chain the game draws, and `postFX_WSE2.fx` holds what WSE2 adds
to it - the ambient occlusion passes, the sun shafts and the FXAA, which `postFX.fx`
reaches by including it.

A module may ship a `PostFx.fx` of its own, and then the engine takes that one and nothing
here is involved: the occlusion and the shafts are simply absent, which the log says and
which is not an error. A module author who wants them adds the include; nothing else about
their own chain has to change.

`Fxaa3_11.h` is NVIDIA's, included under `#if FXAA`, and nothing else supplies it. It
ships beside the two.

These files used to live in the WSE2 SDK, which put the sources we write in one repository
and the sources we write in another, and duly produced two copies of `wse2_shaders.ini`
that had drifted apart. Everything written in HLSL is here now; the SDK keeps what a
modder merges into a module system.

## Requirements

A WSE2 build that searches for `mb_wse2_*` and carries `wse2_shaders.ini` and
`wse2_shaders.brf`. `bUseShaderPairs` and `bUseWSE2Effect` are both on by default, and
nothing needs to be added to `module.ini`.

Nothing here is built under the names the game or a module uses, so a build that predates
that search cannot load these effects at all - there is no longer any route that works by
overwriting a retail or module file.

Both live in this repository, at the root, and a WSE2 release is laid out from here -
so the table the effects were built against is read alongside them rather than kept
somewhere else and allowed to drift. A build that predates them can be brought up to date
by hand: put `wse2_shaders.ini` next to the executable and `wse2_shaders.brf` in
`CommonRes`. On a current build there is no need to touch either - whatever the WSE2
install already has is what gets used.

Without any of these effects WSE2 works normally - those five pairs are reported as
unavailable in the log and the rest of the table does its job.

## Which build to take

Only if you are covering a module WSE2 does not ship a build for.

| Target | Take | Copy to |
| --- | --- | --- |
| Stock Warband, and any module without its own effect | `mb_wse2_2a.fxo`, `mb_wse2_2b.fxo`, `earlyz_wse2.fxo` | the Warband folder |
| Napoleonic Wars | `mb_wse2_2a.fxo`, `mb_wse2_2b.fxo`, `wse2_shaders.ini` | `Modules\Napoleonic Wars` |
| Viking Conquest | `mb_wse2_2a.fxo`, `mb_wse2_2b.fxo` | `Modules\Viking Conquest` |

The built effects are on the releases page, one archive per target. The repository
itself holds the sources they are built from - see Building from source below.

Nothing in that table overwrites anything.

Napoleonic Wars brings its own pairing table because it added a whole layer of skinning
shaders the shipped one knows nothing about - 79 pairs against 58. Viking Conquest needs
no table of its own: the shipped one is already correct for it, character for character.
Viking Conquest built only a `ps_2_a` effect and served both pixel shader profiles from
it; both profiles are built here, so `ps_2_b`-only hardware gets an effect meant for it.
Per-target details are in each folder, in `readme.txt` or in the table's own header.

**Do not copy the root build into a module folder that ships its own effect.** It is the
stock Warband effect and knows nothing of what that module added. Check the module
folder for `mb.fx`, `mb_2a.fxo` or `mb_2b.fxo` first; if any is there, that module needs
a build of its own, not this one.

## Checking that it took

In `rgl_log.txt`:

    EFFECT file=mb_wse2_2a.fxo

That line names the effect the search settled on, so it says which of the five steps
above won. A bare `mb_2a.fxo` means no WSE2 effect was found at all.

    SHADER PAIRS file=... accepted=58 rejected=0 unavailable=0

`unavailable` counts pairs whose technique the loaded effect does not declare, and drops
to zero once the right build is in place. `rejected` means a line that disagrees with
the resources, and should be zero either way.

    MESH SHADER CENSUS meshes=... cpuskinned=... skinshader_nodata=... pairedskin=... pairednoskin=...

`pairedskin` and `pairednoskin` are how many mesh definitions the table actually
redirected; `cpuskinned` and `skinshader_nodata` are what is left over.

## Building from source

Each folder holds the shader source its build came from and a `compile_fx.bat` with the
flags that target needs - they differ between targets, and the comments in each say why.
`fxc.exe` and `D3Dcompiler_47.dll` are in the repository root, so a checkout rebuilds
without anything else installed.

The compile profiles are named in the source by the job they do - `VS_PROFILE`,
`VS_PROFILE_EXT`, `PS_PROFILE`, `PS_PROFILE_EXT`, `PS_PROFILE_HIGH` - rather than by a
version, so one source yields both shader models. Building with `/D SHADER_MODEL_3`
collapses all five onto `vs_3_0`/`ps_3_0`; without it they expand to exactly the profiles
the retail source used. The root `compile_fx.bat` does all three builds. Napoleonic Wars and
Viking Conquest build the shader model 2 pair only so far, which the search handles by
itself.

The builds are reproducible: running `compile_fx.bat` on an unchanged source produces
an effect byte for byte identical to the one published, so a release asset can be
checked against the sources it claims to come from.

To cover a module that ships its own effect, start from that module's own shader source,
add the five techniques, and build it under the `mb_wse2_*` names - then it drops into
the module folder without replacing anything the module shipped.

## Sources

The root `mbsrc.fx` is the retail Warband shader source. The sources under
`Napoleonic Wars` and `Viking Conquest` come from those modules, and are included so the
builds can be reproduced and audited; apart from the added techniques they are unchanged.

## Layout

    mbsrc.fx                     retail Warband shader source, techniques added
    earlyz_wse2.fx               the depth pre-pass, rewritten from a disassembly
    compile_fx.bat               builds all four effects from the two sources
    fx_configuration.h           needed to compile, unchanged from the game
    fxc.exe, D3Dcompiler_47.dll  the shader compiler

    postFX.fx                    the post processing chain, compiled by the engine
    postFX_WSE2.fx               what WSE2 adds to it: occlusion, sun shafts, FXAA
    Fxaa3_11.h                   NVIDIA's, included by the above

    wse2_shaders.ini             the pairing table a WSE2 release ships
    wse2_shaders.brf             the shader records that go with it
    wse2_shaders.py              builds that .brf from the record layout

    Napoleonic Wars/             the module's source, build script, pairing table, postFX
    Viking Conquest/             the module's source, build script, notes, postFX

The compiled effects are not in the repository; they are published as release assets.
