// The depth pre-pass, rewritten.
//
// TaleWorlds never published earlyZ.fx - the pack that carried mbsrc.fx did not include it,
// no module ships it. Only the compiled earlyz.fxo exists. So this is written from a
// disassembly of that file, archived beside the project, and it is meant to be behaviourally
// identical to it except for one addition.
//
// WHAT MUST NOT CHANGE, because the engine depends on all of it:
//
//   - the depth encoding, Pos.z * (1 / far_clip). Everything that reads the depth target -
//     the ambient occlusion, the sun shafts, the depth of field, the soft waterline, the
//     foam - decodes it that way.
//   - the parameter names. The engine looks them up by name: far_clip, alpha_ref,
//     earlyz_alphatest_texture, matViewProj, matWorldViewProj, matWorldArray.
//   - the technique names, looked up the same way, and the sampler register s9.
//   - the alpha test as a texkill against alpha_ref, which the engine sets to the very
//     reference the frame is cut at.
//   - the instancing path, and the thirty-two bone array.
//
// WHAT IS NEW: the wind. Since the foliage was let into this pass it has been written here
// in its resting pose and drawn swaying, so the silhouette lags behind the bush and the
// occlusion, the shafts and the focus all read it in the wrong place. The wind term here
// must be the same expression as the one in mbsrc.fx, to the letter - a term that differs
// even slightly leaves the silhouette lagging differently, which is worse than not having
// it. The two files live in one repository and build from one script for that reason.
//
// This effect is called earlyz_wse2.fxo and overwrites nothing the game shipped, exactly as
// mb_wse2_*.fxo does. A module's own earlyZ.fxo still wins over it.

float4x4 matWorldViewProj;
float4x4 matViewProj;
float4x4 matWorldArray[32];
float far_clip;
float alpha_ref;

// The mesh transform, the eye, and the distance at which the module stops drawing its
// detail. None of these is about the wind: they are here for a twin that has to DROP a
// surface, because the frame drops it.
//
// The case is the billboard card of a tree. Its own vertex shader in mbsrc.fx throws the
// card behind the camera inside flora_detail_clip - the real tree is drawn there instead -
// and a depth pass that does not know this writes a flat still card straight through the
// swaying crown. Everything that reads the depth then takes the pixels of a moving leaf for
// the distance behind it: pale leaves that do not move, and no foliage key turns them off,
// because the card never needed the foliage exception to be in this pass at all.
//
// The threshold is copied from mbsrc.fx and fx_configuration.h and has to stay equal to it.
float4x4 matWorld;
float4 vCameraPos;
float flora_detail = 40.0f;

#define FLORA_DETAIL_FADE_MUL	(3.0f / 4.0f)
#define flora_detail_fade		(flora_detail * FLORA_DETAIL_FADE_MUL)
#define flora_detail_fade_inv	(flora_detail - flora_detail_fade)
#define flora_detail_clip		(max(0, flora_detail_fade - 20.0f))

// The wind needs these - they are not in the stock effect at all. An engine that does not
// know them leaves vWse2FloraWind at zero, and zero is no wind, so this file still behaves
// as the stock one did.
float time_var;
float4 vWse2FloraWind = {0.0f, 0.0f, 0.0f, 0.0f};
// Which way the weather is going, as a unit vector on the ground. Copied from mbsrc.fx along
// with the function that reads it; (1, 0) is the world-aligned behaviour that was there
// before, to the bit.
float2 vWse2WeatherDir = {1.0f, 0.0f};

texture earlyz_alphatest_texture;

sampler earlyz_alphatest_sampler : register(s9) = sampler_state
{
	Texture = earlyz_alphatest_texture;
};

struct VS_OUTPUT_EARLYZ
{
	float4 Pos   : POSITION;
	float2 Tex0  : TEXCOORD0;
	float  Depth : TEXCOORD1;
};

// The billboard card's output: the plain one plus how far the module has faded it, which has to
// reach the pixel because that is where the frame decides the card's fate too.
struct VS_OUTPUT_EARLYZ_FADE
{
	float4 Pos   : POSITION;
	float2 Tex0  : TEXCOORD0;
	float  Depth : TEXCOORD1;
	float  Fade  : TEXCOORD2;
};

// Copied from mbsrc.fx and not adapted. If one of the two is ever touched the other has to
// be touched with it, or the silhouette and the mesh part company.
float3 calc_flora_wind(float2 world_xy, float weight)
{
	// Everything below works in the weather's frame rather than the world's: one axis along
	// the way the wind is going and one across it. At the default direction (1, 0) the two
	// projections ARE the world x and y, so the frame costs two dot products and no more.
	//
	// It is NOT the old picture to the bit even then, and the earlier note here saying so was
	// wrong: the time term below has since changed sign, so at the default direction the gust
	// pattern now rolls towards +x where it used to roll towards -x. Nothing can tell the
	// difference, because an axis with no direction has no right way round - which is exactly
	// why the sign went unnoticed until the weather gave the axis a direction.
	float2 along = vWse2WeatherDir;
	float2 across = float2(-along.y, along.x);
	float2 ground = float2(dot(world_xy, along), dot(world_xy, across));

	// Time is SUBTRACTED, and that is the whole of which way the wind blows. A point of
	// constant phase in sin(k*s + w*t) travels at -w/k, so adding time rolls the gust
	// pattern backwards along the axis - upwind. While the axis was the world x this meant
	// nothing and nobody could tell; a direction gives the sign a meaning, and the gust has
	// to roll the way the weather is going or it reads as disagreeing with the rain.
	float2 phase = ground * vWse2FloraWind.z - time_var * vWse2FloraWind.w;

	// THE TREMBLE. The gust alone is one slow pattern eleven metres across, so a whole crown
	// leans as a single block - which is what a tree does in a gale and not what a tree does
	// at all. This is the same shape four times finer in space and three times quicker in
	// time, over a pattern under three metres, so neighbouring plants are never quite
	// together and a crown breaks up without anything leaving its place.
	//
	// TWO, and the number was found by eye after arithmetic got close twice and missed both
	// times. What the eye reads as the strength of a wind is SPEED, not travel, and a term's
	// contribution to speed is its share of the travel times its rate. It started at a fifth
	// of the travel at five times the rate, which is 0.2 x 5 = exactly as much speed as the
	// whole gust: the wind looked a third stronger at a setting nobody had touched. Dividing
	// the TRAVEL between the two did nothing about that, because travel was never what had
	// changed. Three brought the sum back to where it had been on paper and still read fast.
	// Two sits a tenth under the old pace and reads right, which is the answer that counts.
	//
	// The source this comes from takes the phase from OBJECT space times a hundred, which
	// makes each vertex tremble on its own. That cannot be had here twice over: merged flora
	// has no object space, the generator having baked the weight instead, and a phase that
	// turns over within one card would shear the card rather than shake it. Four times the
	// gust frequency puts about half a radian across a grass blade, which twists it slightly
	// - that part is wanted - and leaves a tree card coherent.
	//
	// Axes crossed against the gust's so the two patterns cannot lock together.
	//
	// And it takes its travel OUT OF the gust's rather than on top of it - a fifth of the
	// budget against four fifths - because xy is documented as how far a fully weighted
	// vertex travels, and a term added over that quietly makes every existing setting mean
	// something else. Added on top at a quarter it did exactly that: the default of 0.14
	// moved a quarter further than it had, and the wind read as stronger with nobody having
	// touched a number. The split leaves the far end of the travel where it was and changes
	// only what happens along the way.

	// THE SHORTENING, and it is the one that matters. Until now the third component was a
	// literal zero: a vertex travelled sideways and never down, so the plant did not bend, it
	// STRETCHED, by sqrt(1 + (d/h)^2). That is worst on the shortest plants, not the tallest
	// - at half a metre of travel grass of forty centimetres grows by sixty per cent, which
	// reads as a fault rather than as wind, and it is why the wind strength could not be
	// opened up to the weather.
	//
	// Bending at the root instead of stretching costs the tip d^2/2h of height. The shader
	// does not know h and cannot: flora arrives merged, and the same function serves grass
	// and a six metre tree. So h is fixed at the worst case, forty centimetres of grass,
	// which makes the correction EXACT there and harmlessly large everywhere else - a tree
	// crown drops the same two and a half centimetres, on six metres.
	//
	// Written from the travel of a fully weighted vertex and then weighted once, because the
	// drop is linear in the weight while the square of the per-vertex travel would be cubic.
	// At the default travel that is 2.4 cm at the tip, the 6% the stretch was adding.
	float2 tremble = ground * (vWse2FloraWind.z * 4.0f) - time_var * (vWse2FloraWind.w * 2.0f);

	float2 amount = vWse2FloraWind.xy * (0.8f * float2(sin(phase.x), cos(phase.y * 0.5f))
	                                   + 0.2f * float2(sin(tremble.y), cos(tremble.x)));

	// x travels with the wind and y across it, which is why xy were ever a pair with the
	// second half the size of the first: the lean goes with the gust and the recovery is
	// sideways to it.
	float2 move = along * amount.x + across * amount.y;

	return float3(move, -dot(move, move) * 1.25f) * weight;
}

float4x4 build_instance_frame_matrix(float3 vInstanceData0, float3 vInstanceData1, float3 vInstanceData2, float3 vInstanceData3)
{
	const float3 position = vInstanceData0.xyz;
	float3 frame_s = vInstanceData1;
	float3 frame_f = vInstanceData2;
	float3 frame_u = vInstanceData3;

	float4x4 matWorldOfInstance = { float4(frame_s.x, frame_f.x, frame_u.x, position.x),
									float4(frame_s.y, frame_f.y, frame_u.y, position.y),
									float4(frame_s.z, frame_f.z, frame_u.z, position.z),
									float4(0.0f, 0.0f, 0.0f, 1.0f) };

	return matWorldOfInstance;
}

VS_OUTPUT_EARLYZ vs_earlyz(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// The same, and the wind on top. Its own technique rather than a branch in the one above,
// because the weight arrives in COLOR1 and a mesh that is not foliage has no such channel
// in its vertex declaration - asking for one it does not have is how a draw gets garbage.
VS_OUTPUT_EARLYZ vs_earlyz_flora(float4 vPosition : POSITION, float2 tc : TEXCOORD0, float4 vWindWeight : COLOR1)
{
	VS_OUTPUT_EARLYZ Out;

	// Added to the object space position and transformed afterwards, which is what mbsrc.fx
	// does. Taking the world position first and displacing that would be tidier and would
	// not match: on a rotated or scaled plant the two differ.
	vPosition.xyz += calc_flora_wind(((float3)mul(matWorld, vPosition)).xy, vWindWeight.a);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_instanced(float4 vPosition : POSITION, float2 tc : TEXCOORD0,
									 float3 vInstanceData0 : TEXCOORD1,
									 float3 vInstanceData1 : TEXCOORD2,
									 float3 vInstanceData2 : TEXCOORD3,
									 float3 vInstanceData3 : TEXCOORD4)
{
	VS_OUTPUT_EARLYZ Out;

	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);
	float4 vWorldPos = mul(matWorldOfInstance, float4(vPosition.xyz, 1.0f));

	// No wind here, and that is not an omission: vs_flora_Instanced in mbsrc.fx does not
	// apply it either, so instanced foliage does not sway in the frame. Adding it here would
	// make the silhouette sway while the plant stood still - the very fault this file is
	// written to cure, only the other way round.
	Out.Pos = mul(matViewProj, vWorldPos);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_skinned(float4 vPosition : POSITION, float2 tc : TEXCOORD0,
								   float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	VS_OUTPUT_EARLYZ Out;

	float4 vObjectPos = mul(matWorldArray[vBlendIndices.x], vPosition) * vBlendWeights.x
					  + mul(matWorldArray[vBlendIndices.y], vPosition) * vBlendWeights.y
					  + mul(matWorldArray[vBlendIndices.z], vPosition) * vBlendWeights.z
					  + mul(matWorldArray[vBlendIndices.w], vPosition) * vBlendWeights.w;

	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// Thrown away the way the FRAME throws it, which is not by throwing anything: the frame
// multiplies the vertex colour's alpha by the fade and lets the material's alpha test decide,
// per pixel. The first version of this put the vertex at z = -1 instead, and that is a quieter
// fault than it looks - a card's four corners are at different distances, so at the boundary
// some go and some stay, Direct3D clips the triangle against the near plane and re-tessellates
// it, and the wedge that survives is written at z = -1 over the far clip: nearer than anything
// in the scene. In Napoleonic Wars it stood in the depth as a bright sliver across the view.
//
// So the fade travels to the pixel and is tested there, against the same product the frame
// tests - texture alpha times the fade - and the same reference the engine sends.
VS_OUTPUT_EARLYZ_FADE vs_earlyz_billboard(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ_FADE Out;

	float4 vWorldPos = (float4)mul(matWorld, vPosition);
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	float dist_to_vertex = length(view_vec);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	Out.Fade = saturate(0.5f + ((dist_to_vertex - flora_detail_fade) / flora_detail_fade_inv));
	return Out;
}

// The card's own pixel test. The fade is the module's, the reference the engine's, and the
// product of the two with the texture is what the frame's alpha test sees.
float4 ps_earlyz_billboard(VS_OUTPUT_EARLYZ_FADE In) : COLOR
{
	clip(tex2D(earlyz_alphatest_sampler, In.Tex0).a * In.Fade - alpha_ref);
	return In.Depth;
}

float4 ps_earlyz_solid(VS_OUTPUT_EARLYZ In) : COLOR
{
	return In.Depth;
}

float4 ps_earlyz_alphatested(VS_OUTPUT_EARLYZ In) : COLOR
{
	// texkill, which is what the stock effect does: the whole pixel goes, depth included,
	// so a leaf writes no depth where its texture is transparent.
	clip(tex2D(earlyz_alphatest_sampler, In.Tex0).a - alpha_ref);
	return In.Depth;
}

// How far the generated hair is swayed. Ours, and the engine sends it here per mesh and behind
// the same flag the frame uses, so a helmet sitting on the hair material stands still in both.
// Zero is an engine that does not know the parameter, and then this twin is the plain one.
float fWse2HairSway = 0.0f;

// The hair, which the net was otherwise holding out of the depth: its technique reads the clock,
// and a record that reads the clock with no twin is kept out, where it reads as see-through in
// everything that samples the depth. A centimetre of sway is far less wrong than that.
//
// The expression is mbsrc.fx's own, checked against it at build time. Only the ENDS move - the
// ramp is what keeps a crown braid from sliding around the skull - and the texture coordinate is
// deliberately left alone there, so it is left alone here too.
VS_OUTPUT_EARLYZ vs_earlyz_hair(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float hang = saturate((0.02f - vPosition.y) * 8.0f);

	float3 sway;
	sway.x = 0.0100f * sin(5.0f * vPosition.y + 2.0f * time_var) * hang;
	sway.y = 0.0f;
	sway.z = 0.0080f * sin(4.0f * vPosition.y + 1.7f * time_var) * hang;

	vPosition.xyz += sway * fWse2HairSway;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

#define EARLYZ_TECHNIQUE(name, vs, ps) \
	technique name \
	{ \
		pass P0 \
		{ \
			VertexShader = compile vs_2_0 vs(); \
			PixelShader = compile ps_2_0 ps(); \
		} \
	}

EARLYZ_TECHNIQUE(earlyz_normal_solid_shader,                  vs_earlyz,           ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_normal_solid_shader_Instanced,        vs_earlyz_instanced, ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_normal_alphatested_shader,            vs_earlyz,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_normal_alphatested_shader_Instanced,  vs_earlyz_instanced, ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_skinned_solid_shader,                 vs_earlyz_skinned,   ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_skinned_alphatested_shader,           vs_earlyz_skinned,   ps_earlyz_alphatested)

// Named after the records rather than after the job, because that is how the engine finds a
// twin. Both billboard records get it: the fade above is what hides either of them.
EARLYZ_TECHNIQUE(earlyz_tree_billboards_dot3_alpha,           vs_earlyz_billboard, ps_earlyz_billboard)
EARLYZ_TECHNIQUE(earlyz_tree_billboards_flora,                vs_earlyz_billboard, ps_earlyz_billboard)

// Alpha tested: the one material on this record carries a test at 128, and hair without it is a
// solid card.
EARLYZ_TECHNIQUE(earlyz_hair_shader_aniso,                    vs_earlyz_hair,      ps_earlyz_alphatested)

// The one addition, under a name of its own so that an engine which knows nothing of it
// simply does not find it and keeps using the alphatested technique above.
EARLYZ_TECHNIQUE(earlyz_wse2_flora_shader,                    vs_earlyz_flora,     ps_earlyz_alphatested)
