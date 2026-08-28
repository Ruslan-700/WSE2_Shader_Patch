Viking Conquest - shader patch
==============================

It tells the engine which shader to draw a mesh with when the mesh and its
shader disagree about skinning: a mesh that carries bone weights on a shader
that does not skin is skinned on the CPU every frame, and a mesh with no bone
weights on a skinning shader pays 28 extra bytes per vertex and is barred from
instancing and dynamic batching.

Both sides are keyed by SHADER name, not technique name - the names OpenBRF
shows in the shaders tab. The engine checks every line at startup against the
shaders and techniques actually loaded and drops the ones that do not hold up,
so a line that does not apply costs that pair and nothing else. Look for
"SHADER PAIRS" in rgl_log.txt for the tally and one line per entry that did not
survive, and "MESH SHADER CENSUS" for what the pairing saved.

Scope
-----

The module keeps the stock shader set and only adds to it, so it needs no pairing
table of its own: the one WSE2 ships next to the executable is correct here,
character for character. Every line was checked against the shader records the
module actually loads, the stock core_shaders.brf plus
Resource\La_Grandmasters_Shaders.brf, and against the techniques its own effect
declares.

Its own 24 records are all things a pairing cannot help: map, water, flora,
parallax and seasonal shaders, none of which skin. The one exception is
fresnel_shader_bump_spec, used by 95 materials, which does skin but has no
non-skinning counterpart in the set, so it is left alone. It degrades to
specular_shader_skin_bump at lower shader quality, and that one is paired.

The effect
----------

Ten lines of the shipped table are marked as needing the shader patch. The five
skinned face and simple shading techniques they rely on are not declared by the
effect this module ships, so this folder supplies a rebuilt one that adds them;
their shader records ride along in wse2_shaders.brf, which the engine loads by
itself.

Without the rebuilt effect the five marked SkinFallback lines are reported as
unavailable rather than rejected - it is the ordinary state of a stock install,
not a fault - and their five NoSkinFallback counterparts stay accepted but can
never fire, because nothing is put on those shaders in the first place. The
remaining 48 lines work regardless.

mb.fx here is a COMPILED effect saved under that name - that is how the module
ships its own - and the engine looks for <module>\mb.fx before any .fxo, so the
replacement carries the same name and simply goes over the module file. It is
built with PS_2_X = ps_2_a, the profile the module itself used for its single
mb.fx.

It is built from mbsrc.fx, the module's own source with those techniques added:
checked name by name against the original, nothing of the module's own shading is
lost and only twelve names are added. compile_fx.bat rebuilds it, and carries the
two-profile variant as a comment for anyone who would rather give ps_2_b hardware
a build of its own.

Install
-------

  mb.fx  ->  Modules\Viking Conquest, over the one already there

Nothing else. The pairing table and the shader records come with WSE2, and
bUseShaderPairs is on by default.

Notes
-----

The three face pairs cover one shader quality tier each, because a material on
faceshader_high_specular degrades to faceshader_high and then to
faceshader_simple as iShaderQuality drops, and the pairing applies to whichever
one it lands on.

specular_shader_bump_Instanced is tier limited: its counterpart needs shader
quality 2, so below that the line is dropped. There is no lower-tier skinned
bump specmap record to point it at.
