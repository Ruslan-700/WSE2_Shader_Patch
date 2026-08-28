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

## Requirements

A WSE2 build that carries `wse2_shaders.ini` and `wse2_shaders.brf`. `bUseShaderPairs`
is on by default, and nothing needs to be added to `module.ini`.

Copies of both are in this repository, at the root. They are the same files WSE2 ships,
kept here so the table the effects were built against can be read alongside them, and so
a build that predates them can be brought up to date: put `wse2_shaders.ini` next to the
executable and `wse2_shaders.brf` in `CommonRes`. On a current build there is no need to
touch either - whatever the WSE2 install already has is what gets used.

Without this patch WSE2 works normally - those five pairs are reported as unavailable
in the log and the rest of the table does its job.

## Which build to take

The effect is per module, because the engine prefers `<module>\mb.fx` and `<module>\mb_2a.fxo` over the copies in the
Warband folder. Roughly half the modules in circulation ship their own.

| Target | Take | Copy to |
| --- | --- | --- |
| Stock Warband, and any module without its own effect | `mb_2a.fxo`, `mb_2b.fxo` | the Warband folder |
| Napoleonic Wars | `mb_2a.fxo`, `mb_2b.fxo`, `wse2_shaders.ini` | `Modules\Napoleonic Wars` |
| Viking Conquest | `mb.fx` | `Modules\Viking Conquest` |

The built effects are on the releases page, one archive per target. The repository
itself holds the sources they are built from - see Building from source below.

Keep a copy of whatever you overwrite.

Napoleonic Wars brings its own pairing table because it added a whole layer of skinning
shaders the shipped one knows nothing about - 79 pairs against 58. Viking Conquest needs
no table of its own: the shipped one is already correct for it, character for character.
Per-target details are in each folder, in `readme.txt` or in the table's own header.

**Do not copy the root build into a module folder that ships its own effect.** It is the
stock Warband effect and knows nothing of what that module added. Check the module
folder for `mb.fx`, `mb_2a.fxo` or `mb_2b.fxo` first; if any is there, that module needs
a build of its own, not this one.

## Checking that it took

In `rgl_log.txt`:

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

The builds are reproducible: running `compile_fx.bat` on an unchanged source produces
an effect byte for byte identical to the one published, so a release asset can be
checked against the sources it claims to come from.

## Sources

The root `mbsrc.fx` is the retail Warband shader source. The sources under
`Napoleonic Wars` and `Viking Conquest` come from those modules, and are included so the
builds can be reproduced and audited; apart from the added techniques they are unchanged.

## Layout

    mbsrc.fx                     retail Warband shader source, techniques added
    compile_fx.bat               builds mb_2a.fxo and mb_2b.fxo from it
    fx_configuration.h           needed to compile, unchanged from the game
    fxc.exe, D3Dcompiler_47.dll  the shader compiler

    wse2_shaders.ini             copies of what WSE2 ships, for reference
    wse2_shaders.brf

    Napoleonic Wars/             the module's source, its build script and pairing table
    Viking Conquest/             the module's source, its build script and notes

The compiled effects are not in the repository; they are published as release assets.
