///////////////////////////////////////////////////////////////////////////////////
//
// SHADERS FOR VIKING CONQUEST
// LA_GRANDMASTER
//
//
///////////////////////////////////////////////////////////////////////////////////
// APOLOGIES IN ADVANCE - DUE TO THE RUSH OF THE LAST FEW DAYS THIS HAS BECOME A BIT MESSY 
// IT WILL BE TIDIED UP BY ME AS I GO ALONG BUG FIXING
//
///////////////////////////////////////////////////////////////////////////////////
//
//
//
// Mount&Blade Warband Shaders
// You can add edit main shaders and lighting system with this file.
// You cannot change fx_configuration.h file since it holds application dependent 
// configration parameters. Sorry its not well documented. 
// Please send your feedbacks to our forums.
//
// All rights reserved.
// www.taleworlds.com
//
//
///////////////////////////////////////////////////////////////////////////////////
// compile_fx.bat:
// ------------------------------
// @echo off
// fxc /D PS_2_X=ps_2_a /T fx_2_0 /Fo mb_2a.fxo mb.fx
// fxc /D PS_2_X=ps_2_b /T fx_2_0 /Fo mb_2b.fxo mb.fx
// pause>nul
///////////////////////////////////////////////////////////////////////////////////


// Shader model. The compile profiles are named below by the job they do rather than by a
// version, so that one source yields both the shader model 2 pair and a shader model 3
// build from the same technique declarations. This is the structure WSE2 uses for Native,
// brought here unchanged so the three sources can be compared and kept in step.
#if defined (SHADER_MODEL_3)
	#define VS_PROFILE			vs_3_0
	#define VS_PROFILE_EXT		vs_3_0
	#define PS_PROFILE			ps_3_0
	#define PS_PROFILE_EXT		ps_3_0
	#define PS_PROFILE_HIGH		ps_3_0
#else
	#if !defined (PS_2_X)
		#error "define high quality shader profile: PS_2_X ( ps_2_b or ps_2_a ), or SHADER_MODEL_3"
	#endif

	#define VS_PROFILE			vs_2_0
	#define VS_PROFILE_EXT		vs_2_a
	#define PS_PROFILE			ps_2_0
	#define PS_PROFILE_EXT		ps_2_a
	#define PS_PROFILE_HIGH		PS_2_X
#endif

#include "fx_configuration.h"	// source code dependent configration definitions..

////////////////////////////////////////////////////////////////////////////////
//definitions: 
#define NUM_LIGHTS					10
// How many point lights may light one mesh. It is not a second pool: NUM_LIGHTS above is
// the pool, every point light of the render context, and this says how many of them one
// mesh is allowed to pick. Raising it to the pool size costs constant registers and no
// work, because the loops that read iLightIndices run iLightPointCount times, which is how
// many lamps are really in range. The engine still decides the number, clamped to whatever
// this array turns out to declare, so an effect left at four keeps behaving like one.
#define NUM_SIMUL_LIGHTS			NUM_LIGHTS
#define NUM_WORLD_MATRICES			32

// Where the world normal rides, and the one place that knows it. Without a normal map the
// interpolated SunLightDir already IS that normal, which is why this asks.
#if defined (SHADER_MODEL_3)
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	((use_bumpmap) ? float3((In).SunLightDir.w, (In).SkyLightDir.w, (In).ViewDir.w) : (In).SunLightDir.xyz)
#else
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	float3(0.0f, 0.0f, 1.0f)
#endif

#if defined (SHADER_MODEL_3)
	// Worked out rather than carried - see VS_OUTPUT_STANDART. Correct for the structures
	// that still carry the member too, which is why it is written against ShadowTexCoord.
	#define STANDART_SHADOW_TEXEL_POS(In)	((In).ShadowTexCoord.xy * fShadowMapSize)
#else
	#define STANDART_SHADOW_TEXEL_POS(In)	((In).ShadowTexelPos)
#endif

// How far the alpha must move across one pixel before this counts as the edge of a cut-out
// rather than as a gradient somebody painted. A leaf against the sky steps by half or more;
// a soft fade drawn over tens of pixels moves by hundredths. Without this floor a flat area
// of middling alpha has no gradient at all and the rescaling sends it to one - which is how
// a module that leans on alpha to coverage for soft transparency gets its black squares back.
#define SHARPEN_MIN_GRADIENT 0.25f

#if defined (SHADER_MODEL_3)
#define SHARPEN_ALPHA_TEST(a) { float alpha_gradient = fwidth(a); if (fAlphaTestSharpen > 0.0f && alpha_gradient > SHARPEN_MIN_GRADIENT) (a) = saturate(((a) - fAlphaTestSharpen) / alpha_gradient + 0.5f); }

// How much of this pixel the cut-out covers. Where the alpha is FLAT the gradient is nothing,
// the division runs away and the answer saturates to a whole pixel or to none - the opposite
// of the floor above, and deliberate: it is what keeps the inside of a leaf solid whatever
// alpha its texture holds there, so that only the band where the alpha actually crosses the
// threshold comes back partial.
float foliage_coverage(float alpha, float threshold)
{
	return saturate((alpha - threshold) / max(fwidth(alpha), 0.0001f) + 0.5f);
}

// The clip stays exactly where it was and the coverage only softens pixels that were going to
// be drawn anyway. Then the colour is divided by its own alpha: these textures are DXT1, a
// transparent texel returns RGB (0,0,0) by definition, so filtering near an edge returns the
// leaf already multiplied by its coverage - drawn whole that is a dark leaf edge, drawn at a
// partial coverage it is black laid over the background. Floored at a fifth, and that floor is
// NOT a guard against dividing by zero: it bounds how far we are willing to assume a dark texel
// is dark because filtering mixed the format's black into it rather than because it was painted
// that way.
#define FOLIAGE_CUTOUT(c, t) clip((c).a - (t)); float foliage_cover = foliage_coverage((c).a, t); (c).rgb /= lerp(1.0f, max((c).a, 0.2f), fUnpremultiply);
#define FOLIAGE_COVERAGE_OUT(a) if (bAlphaCoverage) (a) = foliage_cover;
#else
#define SHARPEN_ALPHA_TEST(a)
// Shader model 2 keeps the clip it has always had, to the instruction, so the two builds stay
// byte for byte the same where nothing else changed.
#define FOLIAGE_CUTOUT(c, t) clip((c).a - (t));
#define FOLIAGE_COVERAGE_OUT(a)
#endif

// How fine the rain's dimples are against the water's own ripple, and how fast they drift.
static const float WATER_RAIN_SCALE = 30.0f;
static const float WATER_RAIN_SPEED = 0.35f;

// How much brighter a highlight gets at a grazing angle.
#define SPECULAR_FRESNEL_MAX		3.0f

// How much of the sun a leaf passes through itself. Higher than it looks because it
// stands beside the flat 0.34 the foliage already gets, and because this is the one
// moment a tree stops being a silhouette.
#define FLORA_TRANSLUCENCY		0.5f
// How tightly it is confined to looking at the sun. A leaf scatters broadly, so this
// is low by the standards of a highlight - the whole crown should warm, not a spot.
#define FLORA_TRANSLUCENCY_POWER	4.0f
// Crown against underside. Centred on one, so the average brightness of a forest is
// unchanged: the top gains exactly what the bottom loses.
#define FLORA_CANOPY_CONTRAST		0.35f

#define PCF_NONE					0
#define PCF_DEFAULT					1
#define PCF_NVIDIA					2


#define INCLUDE_VERTEX_LIGHTING
#define VERTEX_LIGHTING_SCALER   1.0f	//used for diffuse calculation
#define VERTEX_LIGHTING_SPECULAR_SCALER   1.0f

#define USE_PRECOMPILED_SHADER_LISTS


//put this to un-reachable code blocks..
// The thousand iteration loop is the canary: it cannot fit any shader model 2 profile, so an
// unreachable block that turns out to be reachable fails the build loudly. Shader model 3
// has room for it, so there the pixel is marked instead - magenta is not missed either.
#if defined (SHADER_MODEL_3)
	#define GIVE_ERROR_HERE {Output.RGBColor = float4(1, 0, 1, 1);}
	#define GIVE_ERROR_HERE_VS {Out.Pos = float4(0, 0, 0, 1);}
#else
	#define GIVE_ERROR_HERE {for(int i = 0; i < 1000; i++)		{Output.RGBColor *= Output.RGBColor;}}
	#define GIVE_ERROR_HERE_VS {for(int i = 0; i < 1000; i++)		{Out.Pos *= Out.Pos;}}
#endif

// Shader model 2 clamps a COLOR interpolator to [0,1] in hardware; shader model 3 does not.
// Everything is clamped so this build reproduces the module as it was.
#if defined (SHADER_MODEL_3)
	#define CLAMP_COLOR_OUTPUT(c)	(c) = saturate(c)
#else
	#define CLAMP_COLOR_OUTPUT(c)
#endif

// The point light sum is the one COLOR output that wants more than [0,1], and the ceiling
// is not a guess: ps_main_standart already lets total_light reach 2.0 indoors
// (min(total_light.rgb, 2.0f)), so clamping the interpolator to 1 made it the narrower of
// the two and threw away half the range the pixel shader was prepared to use. It showed up
// as the lamp limit doing nothing - a hall where four torches already reach 1.0 cannot look
// any different with eight, because lamps five to eight land above the ceiling.
//
// Still a ceiling, and deliberately so: attenuation is 1/d^2 with nothing bounding it as
// the distance goes to zero, so without a cap a surface touching a flame goes white. 2.0
// bounds it at exactly what the pixel shader will pass through anyway.
#if defined (SHADER_MODEL_3)
	#define CLAMP_VERTEX_LIGHTING(c)	(c) = min(c, 2.0f)
#else
	#define CLAMP_VERTEX_LIGHTING(c)
#endif

// Shader model 3 has no fixed function fog stage, so the blend is done here, last.
#if defined (SHADER_MODEL_3)
	#define APPLY_FOG(col_rgb, fog)	(col_rgb) = lerp(vFogColor.rgb, (col_rgb), apply_fog_tint(saturate(lerp(1.0f, (fog), vFogColor.a))))
#else
	#define APPLY_FOG(col_rgb, fog)
#endif

//#define NO_GAMMA_CORRECTIONS

#ifdef NO_GAMMA_CORRECTIONS
	#define INPUT_TEX_GAMMA(col_rgb) (col_rgb) = (col_rgb)
	#define INPUT_OUTPUT_GAMMA(col_rgb) (col_rgb) = (col_rgb)
	#define OUTPUT_GAMMA(col_rgb) (col_rgb) = (col_rgb)
#else
	#define INPUT_TEX_GAMMA(col_rgb) (col_rgb) = pow((col_rgb), input_gamma.x) 
	#define INPUT_OUTPUT_GAMMA(col_rgb) (col_rgb) = pow((col_rgb), output_gamma.x) 
	#define OUTPUT_GAMMA(col_rgb) (col_rgb) = pow((col_rgb), output_gamma_inv.x) 
#endif
	
#ifdef DONT_INIT_OUTPUTS
	#pragma warning( disable : 4000)
	#define INITIALIZE_OUTPUT(structure, var)	structure var;
#else
	#define INITIALIZE_OUTPUT(structure, var)	structure var = (structure)0;
#endif

#pragma warning( disable : 3571)	//pow(f,e)


//Categories..
#define OUTPUT_STRUCTURES
#define FUNCTIONS

//Constant categories
#define PER_MESH_CONSTANTS
#define PER_FRAME_CONSTANTS
#define PER_SCENE_CONSTANTS
#define APPLICATION_CONSTANTS

//Shader categories
#define MISC_SHADERS
#define UI_SHADERS
#define SHADOW_RELATED_SHADERS
#define WATER_SHADERS
#define SKYBOX_SHADERS
#define HAIR_SHADERS
#define FACE_SHADERS
#define FLORA_SHADERS
#define MAP_SHADERS
#define SOFT_PARTICLE_SHADERS
#define STANDART_SHADERS
#define STANDART_RELATED_SHADER
#define OCEAN_SHADERS
#ifdef USE_NEW_TREE_SYSTEM
#define NEWTREE_SHADERS
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef PER_MESH_CONSTANTS
	float4x4 matWorldViewProj;
	float4x4 matWorldView;
	float4x4 matWorld;

	float4x4 matWaterWorldViewProj;
	float4x4 matWorldArray[NUM_WORLD_MATRICES] : WORLDMATRIXARRAY;
	//float4   matBoneOriginArray[NUM_WORLD_MATRICES];

	float4 vMaterialColor = float4(255.f/255.f, 230.f/255.f, 200.f/255.f, 1.0f);
	float4 vMaterialColor2;
	float fMaterialPower = 16.f;
	float4 vSpecularColor = float4(5, 5, 5, 5);
	float4 texture_offset = {0,0,0,0};

	int iLightPointCount;
	int	   iLightIndices[NUM_SIMUL_LIGHTS] = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
	
	bool bUseMotionBlur = false;
	float4x4 matMotionBlur;
#endif

////////////////////////////////////////
#ifdef PER_FRAME_CONSTANTS
	float time_var = 0.0f;
	float4x4 matWaterViewProj;
	

#endif

////////////////////////////////////////
#ifdef PER_SCENE_CONSTANTS
	float vTimer = 0.0f;
	
	float vSeason = 1.0f;
	
	
	
	
//WAVE CONSTANTS
	float4 vWaveInfo = 0.0;
	float4 vWaveOrigin = 0.0;
	
//WIND VARIABLES
	float vWindStrength = 0.01f;
	float vWindDirection = 0.01f;
//
	// The fog colour, and whether there is fog at all in its alpha. Shader model 2 never
	// needed it here - the fixed function stage read D3DRS_FOGCOLOR. Alpha zero is the
	// engine saying nothing, and APPLY_FOG then leaves the colour exactly as it was.
	float4 vFogColor = {0.0f, 0.0f, 0.0f, 0.0f};

	// The threshold each kind of foliage cuts itself out at - flora in x, grass in y. The
	// values are the module's own literals, so the frame is unchanged; what the parameter is
	// for is to let the engine ask which techniques cut themselves out, which is what the
	// depth pre-pass needs to know before it may write a leaf into the depth texture. The
	// engine never writes to it.
	float2 vWse2FoliageClip = {0.05f, 0.1f};
	// How much of each colour a metre of this water absorbs. Beer's law, and the numbers are
	// solved by the engine from the very tint and visibility the underwater fog already uses, so
	// that looking down into the water and swimming under it agree with each other instead of
	// being two unrelated guesses. Zero absorbs nothing, which is the picture before this existed.
	float4 vWse2WaterAbsorb = {0.0f, 0.0f, 0.0f, 0.0f};
	// Where the world map's relief is shaded from: [0] the direction now, [1] the direction
	// its vertex colours were baked with. w of the first weighs the correction between them,
	// and nought is the switch-off - what an engine that never heard of this sends, what
	// every scene but the map sends, and what the map itself sends while its sun stands
	// still. See get_map_relief_shading.
	float4 vWse2MapRelief[2] = {{0.0f, 0.0f, -1.0f, 0.0f}, {0.0f, 0.0f, -1.0f, 0.0f}};
	// Light through a leaf, and light down a plant. No flora vertex shader declares a
	// normal, so a tree here is lit the same from every side and at every hour, and the
	// author's attempt at it is a flat six per cent of the sun. Neither term needs a
	// normal: one asks where the eye is relative to the sun, the other reads the height
	// weight the engine bakes for the wind.
	//
	// Off by default, so an engine that does not set it leaves the foliage flat.
	bool bFloraDirectionalLight = false;

	float fFogDensity = 0.05f;
	// Height fog. x: the height the air starts thickening below, in world units. y: one over
	// the distance it takes to thicken, so the shader multiplies rather than divides. z: how
	// much thicker it gets at the bottom. w: zero when the scene wants none, and zero for a
	// caller that must not have it at all - the world map, whose heights are single digit map
	// units and would be swamped by any threshold meant for a scene in metres. The engine
	// decides that one, so no shader here has to know which caller it is serving.
	//
	// Not behind the shader model 3 gate, and deliberately: this one is reached through a
	// script operation, and a module calling an operation on a model 2 machine would get
	// nothing at all with nothing to say why.
	//
	// All zeroes means off, which is what an engine that does not know this parameter sends.
	float4 vHeightFog = {0.0f, 0.0f, 0.0f, 0.0f};
#if defined (SHADER_MODEL_3)
	// The sky, projected onto nine spherical harmonics at scene load and sent every frame.
	// The first three say what the sky gives at a height whichever way one turns, which the
	// hemisphere already knows; the other six say which way round the horizon it comes from,
	// which two flat colours cannot say at all.
	//
	// [0].w is the strength, and zero there is no sky - which is what an engine that never
	// heard of this sends, and what the engine itself sends at night and indoors.
	//
	// The tenth entry belongs to the reflection rather than the ambient: xyz is one over the
	// cube's own average, per channel, and w the strength. Zero there is no reflection.
	float4 vWse2SkyCube[10] = {
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}};
	// The sky cube on its own, as the multiplier it is: mid grey is one, brighter is where
	// the cube lifts the ambient and darker where it lowers it.
	bool bSkyAmbientCubeDebug = false;
	// The air between a surface and whatever it reflects: rgb is the fog's own colour and w
	// how far towards it the reflection has gone. Zero in w is clear air.
	float4 vWse2SkyFog = {0.0f, 0.0f, 0.0f, 0.0f};
#endif
#if defined (SHADER_MODEL_3)
	// How much of a surface's own roughness is believed when it reflects the sky. Zero reflects
	// sharply whatever the material says, which is what this did before.
	float fSkyReflectionBlur = 0.0f;
	// Which mip level of the cube carries the lobe the engine filtered. It follows the face size,
	// so the engine sends it rather than leaving the shader to guess.
	float fSkyCubeLobeLevel = 2.0f;
	// Driven to one while a probe is changing hands, which sends the reflection to the smooth end
	// of its range - and that end is the nine ambient terms, which the engine IS interpolating, so
	// the sharp sample dissolves exactly where it would have jumped. Uniform; costs nothing.
	float fSkyCubeTransition = 0.0f;
	// The sky is the other half of the light outdoors and the whole of it under cloud, and
	// nothing here ever reflected it: every reading of vSkyLightColor in this file is diffuse.
	// So mail and silk under an overcast sky, or in the shade of a wall, carry no highlight at
	// all and read as painted cloth.
	//
	// Off by default, so an engine that does not set it leaves the highlights alone.
	// Lets the hemisphere lean toward the sky instead of along the surface, and tints it: the
	// band of air at the horizon takes the fog's hue, and the sky is brightest around the sun.
	// Off by default, and off is retail behaviour exactly - including retail's own bug, which
	// this is also the fix for.
	bool bDirectionalAmbient = false;
	// Off by default, so an engine that does not set it leaves the highlights alone.
	bool bSpecularFresnel = false;
	// Blood decals, in the skeleton's bind pose, four float4 each:
	//   [0] xyz the point,         w 1 / radius
	//   [1] xyz tangent / radius,  w the tile
	//   [2] xyz binormal / radius, w the tile
	//   [3] xyz normal / depth,    w strength
	//
	// Bind pose, because that is the one space a stain can sit still in: the skin moves
	// under the animation and the LOD changes under the camera, but a point written
	// against the rest pose is the same point on the same elbow in every one of them.
	//
	// Four of them, and four is not a taste: ps_3_0 cannot address a constant array with a
	// loop counter, so fxc emulates the index with a compare over every element - a ladder
	// of thirty two per access and 172 instructions of loop body for ONE decal. A compile
	// time count unrolls instead, every index becomes literal and the ladders go away.
	//
	// The price of that is paid by every bloodied pixel whether the slots are used or not,
	// which is why four and not sixteen. The engine zeroes what it does not fill.
	float4 vWse2BloodHits[16];
	// Whether there is any blood on this mesh at all. One uniform compare keeps the whole
	// of the above away from the mesh next door, which is nearly every mesh in a battle.
	int iWse2BloodHitCount = 0;
	// What blood multiplies the skin by. Dark and almost pure red, because a stain
	// absorbs rather than paints.
	float4 vWse2BloodColor = float4(0.35f, 0.03f, 0.02f, 1.0f);
	// The strongest lamp, worked out per pixel, for meshes whose light is baked. Their baked
	// channel is worth about four levels of 255 and is not in tangent space at all, so it has
	// never agreed with the bumps it was lighting. Off is the decode that was there.
	bool bStaticMeshPointLights = false;
	// How much of a torch or a brazier reaches the highlight on skin. Zero is what this did
	// before - the highlight came from the sun alone, and indoors the sun is black.
	float fWse2FaceLampSpecular = 0.0f;
	// How much of a lamp reaches the highlight on a weapon. Zero is what this family did
	// before - its highlight came from the sun alone.
	float fWeaponLampSpecular = 0.0f;
	// The same for hair, which has no specular of its own from any lamp at all.
	float fWse2HairLampSpecular = 0.0f;
	// That streak on its own, the head black underneath.
	bool bWse2HairLampSpecularDebug = false;
	// Surf where the water meets the land.
	bool bWaterFoam = false;
	// The foam on its own, the water black underneath, which is the only way to tell the band
	// from the shoreline fade it sits on.
	bool bWaterFoamDebug = false;
	// x: how far from the edge the surf reaches, as one over the metres. y: how white it gets.
	// Zero in either is no foam, and what an engine that never heard of this sends.
	float4 vWse2Foam = {0.0f, 0.0f, 0.0f, 0.0f};
	// The sun's own reflection on the water, as opposed to the sky's.
	bool bWaterSunGlint = false;
	bool bWaterSunGlintDebug = false;
	texture foam_texture;
	// x: how hard the rain is stippling the water, nought to one and already multiplied by the
	// setting. Zero is dry weather - and what an engine that never heard of this sends.
	float4 vWse2Rain = {0.0f, 0.0f, 0.0f, 0.0f};
	// Which way the weather is going, as a unit vector. Length is not strength: the engine
	// normalises it, because the vector it comes from is the rain's slant.
	float2 vWse2WeatherDir = {1.0f, 0.0f};
	// The one fog factor made three: rgb are the powers each channel is raised to and w how far
	// toward them to go. All ones and a zero is the flat fog this had before, to the bit.
	float4 vWse2FogTint = {1.0f, 1.0f, 1.0f, 0.0f};
	// How far below the cut-out threshold the alpha is rescaled, so that the edge a test
	// produces is one pixel wide instead of a staircase. Zero leaves the test alone, and it
	// only does anything where alpha to coverage is running.
	float fAlphaTestSharpen = 0.0f;
	// How much of the filtering's own multiplication to undo on a cut-out texel. Zero is what
	// this did before the key existed.
	float fUnpremultiply = 0.0f;
	// Whether the cut-out writes its coverage instead of a flat alpha.
	bool bAlphaCoverage = false;
	bool bSkyLightSpecular = false;
	// The sky highlight on its own, everything else black. A term this soft does not read
	// against a lit scene.
	bool bSkyLightSpecularDebug = false;
	// How wide the sky's own highlight is, as a fraction of the material's exponent. A narrow
	// lobe keeps the whole of the cube's content inside its own footprint and reads as a second
	// picture pasted beside the sun's glint; wide, the same expression becomes specular map
	// times sky colour times what the cube holds in the mirrored direction - which IS a
	// reflection, reached by turning a number rather than by adding a term.
	float fSkySpecularPower = 0.25f;
	// How much the sky highlight is confined to metal; see the engine key of the same name.
	// Zero is what this did before the setting existed.
	float fSkySpecularMetal = 0.0f;
	// How much the weapon's environment term stands on its own as a reflection instead of being
	// a picture lit by whatever light falls on the blade. Zero is retail behaviour to the bit.
	float fSkyReflectionMirror = 0.0f;
#endif

	float3 vSkyLightDir;
	float4 vSkyLightColor;
	float3 vSunDir;
	float4 vSunColor;
	
	float4 vAmbientColor = float4(64.f/255.f, 64.f/255.f, 64.f/255.f, 1.0f);
	float4 vGroundAmbientColor = float4(84.f/255.f, 44.f/255.f, 54.f/255.f, 1.0f);

	float4 vCameraPos;
	float4x4 matSunViewProj;
	float4x4 matView;
	float4x4 matViewProj;
	
	float3 vLightPosDir[NUM_LIGHTS];
	float4 vLightDiffuse[NUM_LIGHTS];
	// One over the square of each lamp's range, which is what point_light_window needs and
	// saves a divide per lamp per vertex. An array of its own rather than a fourth component
	// of vLightPosDir, which would have cost nothing in registers, because a float3 array
	// already occupies whole ones and wastes the w. But widening that parameter would mean
	// an engine predating this one writes three floats per element into a four float
	// parameter and scrambles every lamp position - a worse failure than ten registers. Zero
	// is the default and means the engine never said, so the window is off and the lamp
	// behaves exactly as it always did.
	float vLightRangeSqInv[NUM_LIGHTS] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
	float4 vPointLightColor;	//agerage color of lights
	
	float reflection_factor;
#endif

////////////////////////////////////////
#ifdef APPLICATION_CONSTANTS
	bool use_depth_effects = false;
	// How much of the sun's glow a surface standing in front of it may take, as a share of the
	// whole flare. One is retail: the smaller of a depth and one is that depth, so an engine that
	// never heard of this parameter leaves the sun flare exactly as it was.
	float fWse2SunFlareAirlight = 1.0f;
	float far_clip_Inv;
	float4 vDepthRT_HalfPixel_ViewportSizeInv;

	float fShadowMapNextPixel = 1.0f / 4096;
#if defined (SHADER_MODEL_3)
	// Spreads the shadow lookup over a wider patch of the shadow map than the single texel
	// the stamp in GetSunAmount covers, which is what turns a shadow edge from a staircase
	// into a gradient. A bool rather than a width, because only a bool becomes a boolean
	// constant register: fxc gives `if b0` a real branch and flattens a comparison against
	// an int into both paths plus a select, taps and all. The default is load-bearing - an
	// engine that knows nothing of this parameter leaves it false and the shader behaves
	// exactly as it always did.
	bool bSoftShadows = false;
	// How far that patch reaches, in texels, per axis. The engine works it out from the size
	// of the shadow map box in metres and the resolution the player picked, so the blur is a
	// width on the ground instead of a width in the map: a generated battle map covers up to
	// 1023 m in the same texels a handmade scene spends on 200. Per axis, because the box is
	// fitted to the scene and is rarely square.
	//
	// Two is what the shader did before anyone sent anything, so an engine that does not know
	// this parameter leaves the old kernel exactly as it was.
	float2 vShadowMapSoftTexels = float2(2.0f, 2.0f);
#endif

	float fShadowMapSize = 4096;

	static const float input_gamma = 2.2f;
	float4 output_gamma = float4(2.2f, 2.2f, 2.2f, 2.2f);			//STR: float4 yapyldy
	float4 output_gamma_inv = float4(1.0f / 2.2f, 1.0f / 2.2f, 1.0f / 2.2f, 1.0f / 2.2f);

	float4 debug_vector = {0,0,0,1};
	
	float spec_coef = 1.0f;	//valid value after module_data!
	// The distance at which grass fades out, in metres. This was a literal 50 inside
	// vs_grass and its variants. The engine sends the configured grass draw distance
	// here, never below 50, and reads the same value back for the terrain generator's
	// block radius, so the two cannot drift. The default is load-bearing: an engine
	// that knows nothing of this uniform leaves it at 50, and grass behaves exactly as
	// it always did.
	float grass_detail = 50.0f;
	
	
	static const float map_normal_detail_factor = 1.4f;
	static const float uv_2_scale = 1.237;
	static const float fShadowBias = 0.00002f;//-0.000002f;
	
	#ifdef USE_NEW_TREE_SYSTEM
		float flora_detail = 40.0f;
		#define flora_detail_fade 		(flora_detail*FLORA_DETAIL_FADE_MUL)
		#define flora_detail_fade_inv 	(flora_detail-flora_detail_fade)
		#define flora_detail_clip 		(max(0,flora_detail_fade - 20.0f))
	#endif

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// Texture&Samplers
#if defined(USE_SHARED_DIFFUSE_MAP) || !defined(USE_DEVICE_TEXTURE_ASSIGN)
	texture diffuse_texture;
#endif

#ifndef USE_DEVICE_TEXTURE_ASSIGN
	texture diffuse_texture_2;
	texture specular_texture;
	texture normal_texture;
	texture env_texture;
#if defined (SHADER_MODEL_3)
	// Six faces of sky, rendered from the scene's own dome at load, and the same render the
	// ambient's nine numbers are projected from. Never cubic_texture: that one is bound per
	// material to a mesh's own environment map, and writing the engine's sky into it would
	// take that control away from every mod using it.
	texture sky_cube_texture;
	// Sixteen splashes in a four by four grid, alpha only, generated by the engine at
	// device restore. A painted file can replace it later without touching the shader.
	texture blood_splat_texture;
#endif
	texture shadowmap_texture;

	texture cubic_texture;
	
	texture depth_texture;
	texture screen_texture;

	#ifdef USE_REGISTERED_SAMPLERS
	sampler ReflectionTextureSampler 	: register(fx_ReflectionTextureSampler_RegisterS 		) = sampler_state	{  Texture = env_texture;		}; 
	sampler EnvTextureSampler			: register(fx_EnvTextureSampler_RegisterS				) = sampler_state	{  Texture = env_texture;		};
#if defined (SHADER_MODEL_3)
// The baked sky, on the register DiffuseTextureSamplerNoWrap holds - declared in every branch
// of this file and sampled by nothing at all, so it shares a slot with no one. The module's own
// environment map stays where it is, on s1, and is untouched.
sampler SkyCubeSampler : register(fx_DiffuseTextureSamplerNoWrap_RegisterS)
{
	Texture = sky_cube_texture;
	AddressU = CLAMP;
	AddressV = CLAMP;
	AddressW = CLAMP;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
};
#endif
	sampler Diffuse2Sampler 			: register(fx_Diffuse2Sampler_RegisterS 				) = sampler_state	{  Texture = diffuse_texture_2;	}; 
	sampler NormalTextureSampler		: register(fx_NormalTextureSampler_RegisterS			) = sampler_state	{  Texture = normal_texture;	}; 
	sampler SpecularTextureSampler 		: register(fx_SpecularTextureSampler_RegisterS 			) = sampler_state	{  Texture = specular_texture;	}; 
	sampler DepthTextureSampler 		: register(fx_DepthTextureSampler_RegisterS 			) = sampler_state	{  Texture = depth_texture;	    }; 
	sampler CubicTextureSampler 		: register(fx_CubicTextureSampler_RegisterS 			) = sampler_state	{  Texture = cubic_texture;	    }; 
	sampler ShadowmapTextureSampler 	: register(fx_ShadowmapTextureSampler_RegisterS 		) = sampler_state	{  Texture = shadowmap_texture;	};
	sampler ScreenTextureSampler 		: register(fx_ScreenTextureSampler_RegisterS			) = sampler_state	{  Texture = screen_texture;	};
	sampler MeshTextureSampler 			: register(fx_MeshTextureSampler_RegisterS 				) = sampler_state	{  Texture = diffuse_texture;	}; 
	sampler ClampedTextureSampler 		: register(fx_ClampedTextureSampler_RegisterS 			) = sampler_state	{  Texture = diffuse_texture;	}; 
	sampler FontTextureSampler 			: register(fx_FontTextureSampler_RegisterS 				) = sampler_state	{  Texture = diffuse_texture;	}; 
	sampler CharacterShadowTextureSampler:register(fx_CharacterShadowTextureSampler_RegisterS	) = sampler_state	{  Texture = diffuse_texture;	}; 
	sampler MeshTextureSamplerNoFilter 	: register(fx_MeshTextureSamplerNoFilter_RegisterS 		) = sampler_state	{  Texture = diffuse_texture;	}; 
	sampler DiffuseTextureSamplerNoWrap : register(fx_DiffuseTextureSamplerNoWrap_RegisterS 	) = sampler_state	{  Texture = diffuse_texture;	};
	sampler GrassTextureSampler 		: register(fx_GrassTextureSampler_RegisterS 			) = sampler_state	{  Texture = diffuse_texture;	}; 
	#else 
	
	
	sampler ReflectionTextureSampler 	= sampler_state	{  Texture = env_texture;		AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler EnvTextureSampler			= sampler_state	{  Texture = env_texture;		AddressU = WRAP;  AddressV = WRAP;  MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler Diffuse2Sampler 			= sampler_state	{  Texture = diffuse_texture_2;	AddressU = WRAP; AddressV = WRAP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler NormalTextureSampler		= sampler_state	{  Texture = normal_texture;	AddressU = WRAP; AddressV = WRAP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler SpecularTextureSampler 		= sampler_state	{  Texture = specular_texture;	AddressU = WRAP; AddressV = WRAP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler DepthTextureSampler 		= sampler_state	{  Texture = depth_texture;		AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;    }; 
	sampler CubicTextureSampler 		= sampler_state	{  Texture = cubic_texture;	 	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;   }; 
	sampler ShadowmapTextureSampler 	= sampler_state	{  Texture = shadowmap_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = NONE; MagFilter = NONE;	};
	sampler ScreenTextureSampler 		= sampler_state	{  Texture = screen_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	};
	sampler MeshTextureSampler 			= sampler_state	{  Texture = diffuse_texture;	AddressU = WRAP; AddressV = WRAP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler ClampedTextureSampler 		= sampler_state	{  Texture = diffuse_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler FontTextureSampler 			= sampler_state	{  Texture = diffuse_texture;	AddressU = WRAP; AddressV = WRAP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler CharacterShadowTextureSampler= sampler_state	{  Texture = diffuse_texture;	AddressU = BORDER; AddressV = BORDER; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	sampler MeshTextureSamplerNoFilter 	= sampler_state	{  Texture = diffuse_texture;	AddressU = WRAP; AddressV = WRAP; MinFilter = NONE; MagFilter = NONE;	}; 
	sampler DiffuseTextureSamplerNoWrap = sampler_state	{  Texture = diffuse_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	};
	sampler GrassTextureSampler 		= sampler_state	{  Texture = diffuse_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	
	#endif
	
#else 

	sampler ReflectionTextureSampler 	: register(fx_ReflectionTextureSampler_RegisterS 		); 
	sampler EnvTextureSampler			: register(fx_EnvTextureSampler_RegisterS				); 
	sampler Diffuse2Sampler 			: register(fx_Diffuse2Sampler_RegisterS 				); 
	sampler NormalTextureSampler		: register(fx_NormalTextureSampler_RegisterS			); 
	sampler SpecularTextureSampler 		: register(fx_SpecularTextureSampler_RegisterS 			); 
	sampler DepthTextureSampler 		: register(fx_DepthTextureSampler_RegisterS 			);  
	sampler DepthTextureSampler 		: register(fx_CubicTextureSampler_RegisterS 			);
	sampler ShadowmapTextureSampler 	: register(fx_ShadowmapTextureSampler_RegisterS 		);
	sampler ScreenTextureSampler 		: register(fx_ScreenTextureSampler_RegisterS			);
		
	#ifdef USE_SHARED_DIFFUSE_MAP
		sampler MeshTextureSampler 			: register(fx_MeshTextureSampler_RegisterS 				) = sampler_state	{  Texture = diffuse_texture;	}; 
		sampler ClampedTextureSampler 		: register(fx_ClampedTextureSampler_RegisterS 			) = sampler_state	{  Texture = diffuse_texture;	}; 
		sampler FontTextureSampler 			: register(fx_FontTextureSampler_RegisterS 				) = sampler_state	{  Texture = diffuse_texture;	}; 
		sampler CharacterShadowTextureSampler:register(fx_CharacterShadowTextureSampler_RegisterS	) = sampler_state	{  Texture = diffuse_texture;	}; 
		sampler MeshTextureSamplerNoFilter 	: register(fx_MeshTextureSamplerNoFilter_RegisterS 		) = sampler_state	{  Texture = diffuse_texture;	}; 
		sampler DiffuseTextureSamplerNoWrap : register(fx_DiffuseTextureSamplerNoWrap_RegisterS 	) = sampler_state	{  Texture = diffuse_texture;	};
		sampler GrassTextureSampler 		: register(fx_GrassTextureSampler_RegisterS 			) = sampler_state	{  Texture = diffuse_texture;	}; 
	#else   
		sampler MeshTextureSampler 			: register(fx_MeshTextureSampler_RegisterS 				); 
		sampler ClampedTextureSampler 		: register(fx_ClampedTextureSampler_RegisterS 			); 
		sampler FontTextureSampler 			: register(fx_FontTextureSampler_RegisterS 				); 
		sampler CharacterShadowTextureSampler:register(fx_CharacterShadowTextureSampler_RegisterS	); 
		sampler MeshTextureSamplerNoFilter 	: register(fx_MeshTextureSamplerNoFilter_RegisterS 		); 
		sampler DiffuseTextureSamplerNoWrap : register(fx_DiffuseTextureSamplerNoWrap_RegisterS 	);
		sampler GrassTextureSampler 		: register(fx_GrassTextureSampler_RegisterS 			); 
	#endif
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef OUTPUT_STRUCTURES

struct PS_OUTPUT
{
	float4 RGBColor : COLOR;
};

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef FUNCTIONS

//WAVE&OCEAN FUNCTIONS
float GetTimer(float e)
{	
	return vTimer * (10*e); 
}

float4 GetWaveInfo()
{	
	return vWaveInfo; 
}

float4 GetWaveOrigin()
{	
	return vWaveOrigin; 
}


float GetSeason()
{	
	//float Season = 3;//vSeason +1;
	return vSeason; 
}

float GetSeasonWindFactor()	//!
{	
	if ((vSeason > 2.5)) //3= winter
	{
		return 0.25f;
	}
	return 1.0f;
}


//ROTATE 
float2 rotatevector (float2 originalvector, float d)
{
	float radians = d * 0.0174532925; //convert degrees to radians
	//ROTATE
	float2 newvector;
	newvector.x = (cos(radians)*originalvector.x) - (sin(radians)*originalvector.y);
	newvector.y = (sin(radians)*originalvector.x) + (cos(radians)*originalvector.y);
	return newvector;
}




//GET WIND FUNCTIONS
float GetWindAmount(float e)
{	
	float wind = vWindStrength * e; 
	wind = max(1.5,wind);

	return wind; 
}

float GetWindAmountNew(float e, float position_z)
{	
	float wind = vWindStrength * e; 
	wind = max(1.5,wind);

	float z_factor = clamp(position_z * 0.03 - 0.01, 0.0, 0.5);
	
	return wind * z_factor; //!
}

float GetWindDirection(float e)
{	
	return vWindDirection * e; 
}
/////////////////


float GetSunAmount(uniform const int PcfMode, float4 ShadowTexCoord, float2 ShadowTexelPos)
{
	float sun_amount;
	if (PcfMode == PCF_NVIDIA)
	{
#if defined (SHADER_MODEL_3)
		if (bSoftShadows)
		{
			// A tap here is already a hardware 2x2 comparison, so nine of them spaced two
			// texels apart tile a 6x6 footprint with neither gaps nor overlap: three times
			// the width of the single tap below, for nine times its fetches. Two texels is
			// also the widest spacing that tiles - beyond it the taps leave gaps - so the
			// engine only ever asks for less, which overlaps them and narrows the footprint
			// smoothly down to a single tap.
			//
			// Weighted as a triangle, and that weighting is the whole of the shimmer that was
			// reported at the edge of a shadow in Native: tiling the taps settles coverage,
			// which is what the spacing was chosen for, but averaging them is a box filter -
			// continuous in value and not in slope, so a pixel crossing the box's edge makes
			// the penumbra step. Nine multiplies, no new fetches, same footprint.
			const float3 pcfWeights = float3(1.0f, 2.0f, 1.0f);

			sun_amount = 0.0f;

			[unroll] for (int y = -1; y <= 1; ++y)
			{
				[unroll] for (int x = -1; x <= 1; ++x)
					sun_amount += tex2Dproj(ShadowmapTextureSampler, ShadowTexCoord + float4(float2(x, y) * vShadowMapSoftTexels * fShadowMapNextPixel, 0.0f, 0.0f)).r
						* (pcfWeights[x + 1] * pcfWeights[y + 1]);
			}

			sun_amount *= 1.0f / 16.0f;
		}
		else
#endif
		//sun_amount = tex2D(ShadowmapTextureSampler, ShadowTexCoord).r;
		sun_amount = tex2Dproj(ShadowmapTextureSampler, ShadowTexCoord).r;
	}
	else
	{
		float2 lerps = frac(ShadowTexelPos);
#if defined (SHADER_MODEL_3)
		if (bSoftShadows)
		{
			// The same thing where the comparison is done by hand: a triangle filter whose
			// reach the engine gives in texels, taken on the very texel grid the stamp below
			// lands on. The four taps cover a reach of two, and at a reach of one the outer two
			// weights are zero and the inner two are the bilinear stamp itself, so the whole
			// range from soft to plain is one continuous dial.
			//
			// Normalised by the weights that were actually used rather than by a constant. That
			// is what lets the reach be a fraction of a texel: at anything but a whole number
			// the total varies with the sub-texel position, and a constant divisor would make a
			// surface pulse as the camera slid across it.
			float4 taps = float4(-1.0f, 0.0f, 1.0f, 2.0f);
			float4 wx = max(0.0f, vShadowMapSoftTexels.x - abs(taps - lerps.x));
			float4 wy = max(0.0f, vShadowMapSoftTexels.y - abs(taps - lerps.y));

			sun_amount = 0.0f;

			[unroll] for (int y = 0; y < 4; ++y)
			{
				[unroll] for (int x = 0; x < 4; ++x)
				{
					float2 tex = ShadowTexCoord.xy + float2(x - 1, y - 1) * fShadowMapNextPixel;
					sun_amount += ((tex2D(ShadowmapTextureSampler, tex).r < ShadowTexCoord.z)? 0.0f: 1.0f) * wx[x] * wy[y];
				}
			}

			sun_amount /= dot(wx, 1.0f) * dot(wy, 1.0f);
		}
		else
		{
#endif
		//read in bilerp stamp, doing the shadow checks
		float sourcevals[4];
		sourcevals[0] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[1] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + float2(fShadowMapNextPixel, 0)).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[2] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + float2(0, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[3] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + float2(fShadowMapNextPixel, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0f: 1.0f;

		// lerp between the shadow values to calculate our light amount
		sun_amount = lerp(lerp(sourcevals[0], sourcevals[1], lerps.x), lerp(sourcevals[2], sourcevals[3], lerps.x), lerps.y);
#if defined (SHADER_MODEL_3)
		}
#endif
	}
	return sun_amount;
}

////////////////////////////////////////
float get_fog_amount(float d)
{
	//return 1/(d * fFogDensity * 20);
	//   return saturate((fFogEnd - d) / (fFogEnd - fFogStart));
	return 1.0f / exp2(d * fFogDensity);
	//return 1.0f / exp ((d * fFogDensity) * (d * fFogDensity));
}

float get_fog_amount_new(float d, float wz)
{
	// Air is thicker lower down, so mist pools in the hollows while the hilltops stand clear.
	// Below the base the exponent is clamped at zero, so the thickening stops growing rather
	// than running away underground.
	float below = exp2(-max(wz - vHeightFog.x, 0.0f) * vHeightFog.y);

	// THE MULTIPLIER CAN NEVER GO BELOW ONE, and that is the whole compatibility argument -
	// a property of the expression rather than a setting that could be tuned wrong. A module
	// that asks for thick fog to limit visibility gets air at least as thick everywhere as it
	// asked for, and thicker only down in the hollows; nothing anywhere becomes clearer than
	// it was. Do not "simplify" this into a lerp that can dip under one.
	float thicker = 1.0f + vHeightFog.z * vHeightFog.w * below;

	// Folded into the distance because the fog is exp2(-d * density): scaling d by the
	// multiplier is exactly scaling the density by it, and costs one instruction instead of
	// a second exp2.
	return get_fog_amount(d * thicker);
}

////////////////////////////////////////
static const float2 specularShift = float2(0.138 - 0.5, 0.254 - 0.5);
static const float2 specularExp = float2(256.0, 32.0)*0.7;
static const float3 specularColor0 = float3(0.9, 1.0, 1.0)*0.898 * 0.99;
static const float3 specularColor1 = float3(1.0, 0.9, 1.0)*0.74 * 0.99;

float HairSingleSpecularTerm(float3 T, float3 H, float exponent)
{
    float dotTH = dot(T, H);
    float sinTH = sqrt(1.0 - dotTH*dotTH);
    return pow(sinTH, exponent);
}

float3 ShiftTangent(float3 T, float3 N, float shiftAmount)
{
    return normalize(T + shiftAmount * N);
}

float3 calculate_hair_specular(float3 normal, float3 tangent, float3 lightVec, float3 viewVec, float2 tc)
{
	// shift tangents
	float shiftTex = tex2D(Diffuse2Sampler, tc).a;
	
	float3 T1 = ShiftTangent(tangent, normal, specularShift.x + shiftTex);
	float3 T2 = ShiftTangent(tangent, normal, specularShift.y + shiftTex);

	float3 H = normalize(lightVec + viewVec);
	float3 specular = vSunColor.rgb * specularColor0 * HairSingleSpecularTerm(T1, H, specularExp.x);
	float3 specular2 = vSunColor.rgb * specularColor1 * HairSingleSpecularTerm(T2, H, specularExp.y);
	float specularMask = tex2D(Diffuse2Sampler, tc * 10.0f).a;	// modulate secondary specular term with noise
	specular2 *= specularMask;
	float specularAttenuation = saturate(1.75 * dot(normal, lightVec) + 0.25);
	specular = (specular + specular2) * specularAttenuation;
	
	return specular;
}

#if defined (SHADER_MODEL_3)
// The same term with the light's colour as an argument instead of the sun's, for the lamp
// streak. The five argument version above is untouched and still serves the sun; this body
// is COPIED from it with the one substitution, so the two cannot drift apart in silence.
float3 calculate_hair_specular(float3 normal, float3 tangent, float3 lightVec, float3 viewVec, float2 tc, float3 lightColor)
{
	// shift tangents
	float shiftTex = tex2D(Diffuse2Sampler, tc).a;
	
	float3 T1 = ShiftTangent(tangent, normal, specularShift.x + shiftTex);
	float3 T2 = ShiftTangent(tangent, normal, specularShift.y + shiftTex);

	float3 H = normalize(lightVec + viewVec);
	float3 specular = lightColor * specularColor0 * HairSingleSpecularTerm(T1, H, specularExp.x);
	float3 specular2 = lightColor * specularColor1 * HairSingleSpecularTerm(T2, H, specularExp.y);
	float specularMask = tex2D(Diffuse2Sampler, tc * 10.0f).a;	// modulate secondary specular term with noise
	specular2 *= specularMask;
	float specularAttenuation = saturate(1.75 * dot(normal, lightVec) + 0.25);
	specular = (specular + specular2) * specularAttenuation;
	
	return specular;
}
#endif

float HairDiffuseTerm(float3 N, float3 L)
{
    return saturate(0.75 * dot(N, L) + 0.25);
}

float face_NdotL(float3 n, float3 l) 
{

	float wNdotL = dot(n.xyz, l.xyz);
	return saturate(max(0.2f * (wNdotL + 0.9f),wNdotL));
}

// Scales 1/d^2 down to nothing by the time the lamp's range is reached. The shape is
// 1 - (d/r)^4, squared: it sits near one through the first half of the radius and only
// bends in the outer part, so a lamp looks the same close up and merely stops having the
// tail that used to be cut off mid-air. Zero range means the engine never told us, and the
// window is then off, which is what an effect loaded by an older engine wants.
float point_light_window(float LD, float rangeSqInv)
{
	float t = saturate(LD * rangeSqInv);
	t = 1.0f - t * t;
	return t * t;
}

// Which colour the lamp term in the bump techniques is multiplied by. vPointLightColor
// is every lamp in the scene added together and then divided by its own brightest
// channel - a hue and nothing else - which is all the baked channel could be paired
// with, the baked vector not saying which lamp it came from. Once the engine picks the
// strongest lamp per mesh, that lamp's own colour is the right one, flicker and all.
//
// Every term is uniform, so the choice is made once in the preshader, not per pixel.
#if defined (SHADER_MODEL_3)
#define BUMP_POINT_LIGHT_COLOR	((bStaticMeshPointLights && iLightPointCount > 0) ? vLightDiffuse[iLightIndices[0]] : vPointLightColor)
#else
#define BUMP_POINT_LIGHT_COLOR	vPointLightColor
#endif

#if defined (SHADER_MODEL_3)
// One interior lamp, worked out per pixel. The direction arrives in tangent space, so the
// normal map takes part in it - which matters more here than anywhere else, because these
// techniques have no sun and no vertex lighting, and a lamp is the only thing that lights
// the surface at all. The distance is recomputed from the interpolated vector instead of
// being interpolated itself, so the bright spot of a torch a metre from a wall stays inside
// the triangle it belongs to rather than sliding to a corner of it.
//
// k has to be a literal: a pixel shader cannot address constants relatively, and
// iLightIndices is read here. Every call site passes one, and HLSL inlines.
//
// iLightPointCount is how many slots the engine really filled. The unfilled ones are padded
// with the last index of the pool, which is a real lamp once a scene holds ten of them, so
// the slots above the count have to be dropped rather than read.
float3 interior_lamp(const int k, const float3 vec_to_light, const float3 normal,
					 const bool clamp_atten)
{
	const int light_index = iLightIndices[k];
	float LD = dot(vec_to_light, vec_to_light);
	float3 L = normalize(vec_to_light);
	float atten = clamp_atten ? saturate(1.0f / LD) : (1.0f / LD);
	atten *= point_light_window(LD, vLightRangeSqInv[light_index]);
	return (k < iLightPointCount)
		? saturate(dot(normal, L)) * vLightDiffuse[light_index].rgb * atten
		: 0;
}
#endif

float4 calculate_point_lights_diffuse(const float3 vWorldPos, const float3 vWorldN, const bool face_like_NdotL, const bool exclude_0) 
{
	const int exclude_index = 0;
	
	float4 total = 0;
	for(int j = 0; j < iLightPointCount; j++)
	{
		if(!exclude_0 || j != exclude_index)
		{
			int i = iLightIndices[j];
			float3 point_to_light = vLightPosDir[i]-vWorldPos;
			float LD = dot(point_to_light, point_to_light);
			float3 L = normalize(point_to_light);
			float wNdotL = dot(vWorldN, L);
			
			float fAtten = VERTEX_LIGHTING_SCALER / LD * point_light_window(LD, vLightRangeSqInv[i]);
			//compute diffuse color
			if(face_like_NdotL) {
				total += max(0.2f * (wNdotL + 0.9f), wNdotL) * vLightDiffuse[i] * fAtten;
			}
			else {
				total += saturate(wNdotL) * vLightDiffuse[i] * fAtten;
	}
		}
	}
	return total;
}

float4 calculate_point_lights_specular(const float3 vWorldPos, const float3 vWorldN, const float3 vWorldView, const bool exclude_0)
{
	const int exclude_index = 0;
	
	float4 total = 0;
	for(int j = 0; j < iLightPointCount; j++)
	{
		// Slot 0 is the strongest lamp, and the pixel shader already works its specular
		// out per pixel from In.PointLightDir - normal mapped, and damped by 0.5 against
		// the highlight popping when the strongest lamp changes. Summing it here too laid
		// a second, undamped copy over that one, worked out at the vertex and stretched
		// across the triangle, so it ignored the normal map and drowned out the damping it
		// was supposed to respect. The callers passing exclude_0 are exactly the ones whose
		// pixel shader runs that per pixel term.
		//
		// This only became meaningful with the indirection below restored: while the loop
		// walked vLightPosDir by position, "slot 0" named a different lamp here than it did
		// in the pixel shader, and skipping it would have dropped the wrong one.
		if(!exclude_0 || j != exclude_index)
		{
			// The engine sorts the point lights by strength and writes the strongest four
			// into iLightIndices (rglRenderer.cpp, prepareLights); iLightPointCount is how
			// many of those slots are filled, not how many lights exist. Reading
			// vLightPosDir[j] directly therefore lights from the first lamps in scene order
			// rather than the ones actually chosen, so in a room of torches the highlight
			// comes off a different flame than the diffuse light does - measured at nine
			// lamps in one castle hall, where the two readings never once agreed.
			//
			// The indirection was commented out to dodge a loop bug in the fxc of the day,
			// but calculate_point_lights_diffuse above runs the same one in the same shape
			// and has shipped that way since retail, so what fxc choked on was the
			// condition that got commented out with it, not the indexing.
			int i = iLightIndices[j];
			float3 point_to_light = vLightPosDir[i]-vWorldPos;
			float LD = dot(point_to_light, point_to_light);
			float3 L = normalize(point_to_light);
					
			float fAtten = VERTEX_LIGHTING_SPECULAR_SCALER / LD * point_light_window(LD, vLightRangeSqInv[i]);
				
			float3 vHalf = normalize( vWorldView + L );
			total += fAtten * vLightDiffuse[i] * pow( saturate(dot(vHalf, vWorldN)), fMaterialPower); 
		}
	}
	return total;
}


#if defined (SHADER_MODEL_3)
// Where the lobe sits on the roughness scale: the engine filters the bottom level of the chain at
// a Phong exponent of twenty, and the shader turns an exponent into a roughness as
// sqrt(2 / (p + 2)). One number shared with the engine, and this is the half that has to agree.
#define SKY_CUBE_LOBE_ROUGHNESS 0.3015f

// What the sky looks like to a mirror of a given roughness, as a multiplier around one.
//
// A polished surface reflects a POINT of the sky; a rough one reflects a patch. The smooth end of
// that range is already in hand: the second order fit of this same cube - the nine terms the
// ambient is made of - is what the sky looks like to something that reflects everything in front
// of it, it is seamless by construction, and it costs no texture at all.

float3 get_sky_cube_reflection(float3 reflectDir, float roughness)
{
	float3 n = normalize(reflectDir);
	// The mirror in x, as everywhere the cube is read: the faces were written through it.
	float3 mirrored = float3(-n.x, n.yz);
	// Which level this material reflects from, asked for by name rather than left to the
	// derivatives. Uniform, so the divide is done once on the processor.
	float lobeLevel = saturate(roughness / SKY_CUBE_LOBE_ROUGHNESS) * fSkyCubeLobeLevel;
	float3 sharp = texCUBElod(SkyCubeSampler, float4(mirrored, lobeLevel)).rgb * vWse2SkyCube[9].xyz;

	if (roughness <= 0.0f)
		return sharp;

	float3 base = vWse2SkyCube[0].xyz + vWse2SkyCube[1].xyz * n.z + vWse2SkyCube[2].xyz * (n.z * n.z);
	float3 extra = vWse2SkyCube[3].xyz * n.x + vWse2SkyCube[4].xyz * n.y
		+ vWse2SkyCube[5].xyz * (n.x * n.x - n.y * n.y) + vWse2SkyCube[6].xyz * (n.x * n.y)
		+ vWse2SkyCube[7].xyz * (n.x * n.z) + vWse2SkyCube[8].xyz * (n.y * n.z);
	// Divided by the fit's own mean over the whole sphere - the linear term integrates to nothing
	// and z squared to a third - so the smooth end sits around one exactly as the sharp end does,
	// and nothing changes brightness as a surface is made rougher. Unlike the ambient's shape,
	// which divides by the average at each height: there the vertical gradient belongs to the
	// hemisphere and has to go, here it is part of what a mirror sees and has to stay.
	float3 mean = vWse2SkyCube[0].xyz + vWse2SkyCube[2].xyz * (1.0f / 3.0f);
	float3 smoothEnd = (base + extra) / max(mean, 0.0001f);
	float toSmooth = saturate((roughness - SKY_CUBE_LOBE_ROUGHNESS) / (1.0f - SKY_CUBE_LOBE_ROUGHNESS));

	return lerp(sharp, smoothEnd, toSmooth);
}

// The fog in the scale THIS cube is read in. The cube arrives divided by its own average so
// that it multiplies a highlight without changing its level, and the fog has to be divided by
// the same average or it would not mean the same thing. Both are uniform, so the product is
// worked out once on the processor and not per pixel.
//
// The weapon's sphere map does not use this one: there the reflection IS the picture rather
// than a multiplier on it, so the fog goes in at its own strength and replaces it.
#if defined (SHADER_MODEL_3)
// The fog factor is exp2(-d * density), so a power on the factor is a scale on the density -
// which is exactly what a colour-dependent extinction is. One expression, three exponents.
float3 apply_fog_tint(float factor)
{
	return lerp(factor, pow(factor, vWse2FogTint.rgb), vWse2FogTint.w);
}
#endif

#if defined (SHADER_MODEL_3)
// The splash atlas, on the register ClampedTextureSampler holds. That one is declared
// in all four branches above and sampled by nothing at all, so this shares a slot with
// no one - unlike the grass register, which was the obvious candidate and is in use.
//
// Clamped on purpose: a decal is cut to its own tile by saturating the coordinate, and
// the generator leaves every tile a transparent border, so anything outside the stain
// clamps onto that border and contributes nothing.
sampler BloodSplatSampler : register(fx_ClampedTextureSampler_RegisterS) = sampler_state
{
	Texture = blood_splat_texture;
	AddressU = CLAMP;
	AddressV = CLAMP;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
	// Without this the decal has no mip filter at all, and at the fifty metres it now
	// reaches a tile is a few pixels across - the droplets crawl as the camera moves.
	MipFilter = LINEAR;
};

// How much blood covers this pixel, and nothing about how it is lit - the caller multiplies
// what it already has, so a stain in shadow stays in shadow.
//
// Each decal is a disc of a given radius on the skin, cut out of a slab half that deep so
// it cannot reach round to the far side of an arm. Inside the disc the shape is made here
// rather than sampled: a few lobes off a circle, turned by the tile the engine picked, so
// no two hits on one man are the same blot and no atlas has to exist yet. A real splash
// texture replaces this function's middle three lines and nothing else.
float blood_coverage(float3 bindPos)
{
	float coverage = 0.0f;

	[unroll] for (int i = 0; i < 4; ++i)
	{
		float4 hitPoint  = vWse2BloodHits[i * 4 + 0];
		float4 hitTangent = vWse2BloodHits[i * 4 + 1];
		float4 hitBinormal = vWse2BloodHits[i * 4 + 2];
		float4 hitNormal = vWse2BloodHits[i * 4 + 3];

		float3 offset = bindPos - hitPoint.xyz;
		// Already divided by the radius on the way in, so these come out in [-1, 1] across
		// the decal and the shader does no division at all.
		float2 uv = float2(dot(offset, hitTangent.xyz), dot(offset, hitBinormal.xyz));
		float through = dot(offset, hitNormal.xyz);

		// The shape comes out of the atlas, which is the whole reason there is one. Three
		// shapes were made by arithmetic first and all three read as a blot: angular lobes
		// off atan2 cost about 160 compares and took the heaviest ps_3_0 from 239 slots to
		// 455 of 512, sine ripples cost two sincos and left it at 385, and a skewed oval
		// was cheap and still an oval. A fetch is cheaper than any of them and carries a
		// torn rim and separate droplets that no short expression will give.
		//
		// Saturating the coordinate is what cuts the decal to its own tile: outside the
		// stain it clamps onto the tile's transparent border, so no neighbour bleeds in and
		// no disc test is needed.
		float2 tile = float2(hitTangent.w, hitBinormal.w);
		float2 atlasUv = (saturate(uv * 0.5f + 0.5f) + tile) * 0.25f;

		float inside = tex2D(BloodSplatSampler, atlasUv).a * smoothstep(1.0f, 0.55f, abs(through));

		coverage = max(coverage, inside * hitNormal.w);
	}

	return saturate(coverage);
}
#endif

#if defined (SHADER_MODEL_3)
// NOT on the specular stage, where Native puts it: a register is shared per PASS, and this
// module's parallax waters read the specular one live, so fxc refuses the pair outright -
// "overlapping register semantics not yet implemented 's4'". Native's water never reads it,
// which is why the same line is fine there.
//
// And NOT on the clamped stage either, free though it is here: that one is where the blood
// atlas lands, and the blood is coming to this module.
//
// So the cubic stage, whose only reader is the ambientTermType == 2 branch the engine never
// asks for.
sampler FoamTextureSampler : register(fx_CubicTextureSampler_RegisterS) = sampler_state
{
	Texture = foam_texture;
	AddressU = WRAP;
	AddressV = WRAP;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
	MipFilter = LINEAR;
};

// How coarse the foam's ripple is against the water's own, how fast it drifts, and how often
// the painted strip repeats along the shore.
static const float WATER_FOAM_NOISE_SCALE = 6.0f;
static const float WATER_FOAM_NOISE_SPEED = 0.05f;
static const float WATER_FOAM_ALONG_SHORE = 1.0f / 9.0f;
// How far the surf line may wander across its own ramp, in the units wet is measured in -
// one is the whole width of the band - and at what wavelength along the shore. Fractions of
// the band and not metres on purpose: the same numbers then suit a hand's width of surf on a
// steep bank and a wide one on a shelving beach.
//
// The fine figure is dithering and answers the depth target's quantisation; the broad one
// answers the straight runs the terrain's own triangles draw, and wants to be long enough to
// bend one - eleven metres puts three or four bends in a forty metre stretch.
static const float WATER_FOAM_MEANDER = 0.35f;
// In the water's own UV, where a unit is about eleven metres - so these two are bends of
// roughly sixteen and twelve - and in metres along the shore for the third.
static const float WATER_FOAM_MEANDER_SCALE = 4.5f;
static const float WATER_FOAM_MEANDER_SHORE = 0.33f;
// How far the swell is allowed to carry the water line, in WIDTHS OF THE BAND itself. The
// run-up is worth having - a band pinned to a line of constant depth reads as a painted
// stripe - but the metres a wave moves that line by are its height divided by the SLOPE of
// the beach, and on a shelf that is many band widths: the band leaves the shore in the
// troughs and comes back in the crests. And since the swell arrives per VERTEX, a wave
// sampled once per triangle is a saw rather than a sine, so the band leaves in TEETH.
//
// Squashed rather than clipped - x/(1+x) keeps a small movement exactly and bends a large one
// into the ceiling - because a clamp would draw a hard line of its own wherever it saturated.
static const float WATER_FOAM_SWELL_MAX = 0.35f;
// How tight the sun's reflection is. A hundred is about a degree, which is the sun.
static const float WATER_GLINT_POWER = 100.0f;
#endif

float3 fog_the_mirror(float3 mirrored)
{
	return lerp(mirrored, vWse2SkyFog.rgb * vWse2SkyCube[9].xyz, vWse2SkyFog.a);
}

// Blinn's exponent is not a roughness, but it is the only statement a material makes about how
// sharp its highlight is. Uniform, so the root and the divide are done once per material.
float get_sky_cube_roughness()
{
	return saturate(max(sqrt(2.0f / (fMaterialPower + 2.0f)) * fSkyReflectionBlur, fSkyCubeTransition));
}

// The place in the mirror, in the scale of the picture it replaces. The cube's mean is divided out
// at unit brightness rather than per channel, which is what keeps its hue: the cube arrives
// divided by its average in each channel, and using it as it comes would hand back a sunset as
// neutral grey.
float3 mirror_the_place(float3 picture, float3 pictureLevel, float3 worldReflect)
{
	float3 mirrored = get_sky_cube_reflection(worldReflect, get_sky_cube_roughness());
	// Uniform throughout, so the reciprocal, the dot and the divide cost the shader nothing.
	float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;
	float3 hue = cubeMean / dot(cubeMean, 1.0f / 3.0f);

	return lerp(picture, mirrored * hue * dot(pictureLevel, 1.0f / 3.0f), vWse2SkyCube[9].w);
}
#endif

#if defined (SHADER_MODEL_3)
// The sky's own direction, as a multiplier that averages one.
float3 get_sky_cube_shape(float3 worldNormal)
{
	// Normalised because the spherical harmonics are written for a unit direction, and an
	// interpolated vertex normal is not quite one.
	float3 n = normalize(worldNormal);

	// What the sky gives at this height whichever way round one turns. The hemisphere already
	// says this, out of its ground colour and its sky colour, so it is the denominator rather
	// than part of the answer.
	float3 base = vWse2SkyCube[0].xyz + vWse2SkyCube[1].xyz * n.z + vWse2SkyCube[2].xyz * (n.z * n.z);

	// And everything that depends on which way round the horizon the surface faces, which is
	// the one thing two flat colours cannot say at all.
	float3 extra = vWse2SkyCube[3].xyz * n.x + vWse2SkyCube[4].xyz * n.y
		+ vWse2SkyCube[5].xyz * (n.x * n.x - n.y * n.y) + vWse2SkyCube[6].xyz * (n.x * n.y)
		+ vWse2SkyCube[7].xyz * (n.x * n.z) + vWse2SkyCube[8].xyz * (n.y * n.z);

	// One plus the second over the first. With no sky baked every term is zero, base included,
	// and the max leaves exactly one - so a scene the engine has not baked is untouched.
	return 1.0f + extra * (vWse2SkyCube[0].w / max(base, 0.0001f));
}
#endif

float4 get_ambientTerm( int ambientTermType, float3 normal, float3 DirToSky, float sun_amount, float3 DirToSun, float3 worldNormal )
{
	float4 ambientTerm;
	if(ambientTermType == 0)	//constant
	{
		ambientTerm = vAmbientColor;
	}
	else if(ambientTermType == 1)	//hemisphere
	{
		float4 g_vGroundColorTEMP = vGroundAmbientColor * sun_amount;
		float4 g_vSkyColorTEMP = vAmbientColor;
		
		float lerpFactor = (dot(normal, DirToSky) + 1.0f) * 0.5f;
		
		float4 hemiColor = lerp( g_vGroundColorTEMP, g_vSkyColorTEMP, lerpFactor);
#if defined (SHADER_MODEL_3)
		if (bDirectionalAmbient)
		{
			// A surface facing the horizon sees neither the zenith nor the ground but the band of
			// air between them, whose colour the fog already describes. Taken as a HUE and applied
			// as a tint, never as a level: the fog colour is an absolute radiance and indoors the
			// ambient is a hundredth of it, so blending toward it would put daylight on a cellar
			// wall. Normalised by its own brightness, so this can only shift the colour.
			float3 fogHue = vFogColor.rgb / (dot(vFogColor.rgb, 0.3333f) + 0.001f);
			hemiColor.rgb *= lerp(1.0f, fogHue, 1.0f - abs(dot(normal, DirToSky)));

			// And the sky is brightest around the sun. Scattered light, not the sun itself, so it
			// is NOT multiplied by the shadow term - a wall in shadow still faces that part of the
			// sky. Wide and weak on purpose: it is meant to tint a face, not to light it.
			float sunLobe = saturate(dot(normal, DirToSun));
			hemiColor.rgb += vSunColor.rgb * (0.15f * sunLobe * sunLobe);
		}
#endif

#if defined (SHADER_MODEL_3)
		// The sky's own direction, where the engine baked it. This MULTIPLIES rather than
		// replaces: the hemisphere follows the normal map while this is a smooth function of
		// the vertex normal, so the product keeps the bump detail of the one and the direction
		// of the other.
		hemiColor.rgb *= get_sky_cube_shape(worldNormal);
#endif
		ambientTerm = hemiColor;
	}
	else //if(ambientTermType == 2)	//ambient cube 
	{
		float4 cubeColor = texCUBE(CubicTextureSampler, normal);
		ambientTerm = vAmbientColor * cubeColor;
	}
	return ambientTerm;
}

float4x4 build_instance_frame_matrix(float3 vInstanceData0, float3 vInstanceData1, float3 vInstanceData2, float3 vInstanceData3) 
{
	const float3 position = vInstanceData0.xyz;
	//const float  scale = vInstanceData0.w;
	
	
	float3 frame_s = vInstanceData1;
	float3 frame_f = vInstanceData2;
	float3 frame_u = vInstanceData3;//cross(frame_s, frame_f);;
	
	float4x4 matWorldOfInstance  = {float4(frame_s.x, frame_f.x, frame_u.x, position.x ), 
									float4(frame_s.y, frame_f.y, frame_u.y, position.y ), 
									float4(frame_s.z, frame_f.z, frame_u.z, position.z ), 
									float4(0.0f, 0.0f, 0.0f, 1.0f )  };

	return matWorldOfInstance;
}


float4 skinning_deform(float4 vPosition, float4 vBlendWeights, float4 vBlendIndices )
{
	return 	  mul(matWorldArray[vBlendIndices.x], vPosition /*- matBoneOriginArray[vBlendIndices.x]*/) * vBlendWeights.x
			+ mul(matWorldArray[vBlendIndices.y], vPosition /*- matBoneOriginArray[vBlendIndices.y]*/) * vBlendWeights.y
			+ mul(matWorldArray[vBlendIndices.z], vPosition /*- matBoneOriginArray[vBlendIndices.z]*/) * vBlendWeights.z
			+ mul(matWorldArray[vBlendIndices.w], vPosition /*- matBoneOriginArray[vBlendIndices.w]*/) * vBlendWeights.w;
}


#define DEFINE_TECHNIQUES(tech_name, vs_name, ps_name)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_NONE); \
							PixelShader = compile PS_PROFILE_HIGH ps_name(PCF_NONE);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_DEFAULT); \
							PixelShader = compile PS_PROFILE_HIGH ps_name(PCF_DEFAULT);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_NVIDIA); \
							PixelShader = compile PS_PROFILE_HIGH ps_name(PCF_NVIDIA);} } 

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

#define	DEFINE_LIGHTING_TECHNIQUE(tech_name, use_dxt5, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
							

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef MISC_SHADERS	//notexture, clear_floating_point_buffer, diffuse_no_shadow, simple_shading, simple_shading_no_filter, no_shading, no_shading_no_alpha

//shared vs_font
struct VS_OUTPUT_FONT
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
};
VS_OUTPUT_FONT vs_font(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_FONT Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
VertexShader vs_font_compiled_2_0 = compile VS_PROFILE vs_font();
VS_OUTPUT_FONT vs_font_with_skin(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	VS_OUTPUT_FONT Out;

	float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);

	Out.Pos = mul(matWorldViewProj, vObjectPos);

	float3 P = mul(matWorldView, vObjectPos).xyz; //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	float4 vWorldPos = (float4)mul(matWorld,vObjectPos);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
VertexShader vs_font_skin_compiled_2_0 = compile VS_PROFILE vs_font_with_skin();

//---
struct VS_OUTPUT_NOTEXTURE
{
	float4 Pos           : POSITION;
	float4 Color         : COLOR0;
	float  Fog           : FOG;
};
VS_OUTPUT_NOTEXTURE vs_main_notexture(float4 vPosition : POSITION, float4 vColor : COLOR)
{
	VS_OUTPUT_NOTEXTURE Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Color = vColor * vMaterialColor;
	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	//apply fog
	float d = length(P);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_notexture( VS_OUTPUT_NOTEXTURE In ) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor = In.Color;
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
technique notexture
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_notexture();
		PixelShader = compile PS_PROFILE ps_main_notexture();
	}
}

//---
struct VS_OUTPUT_CLEAR_FLOATING_POINT_BUFFER
{
	float4 Pos			: POSITION;
};
VS_OUTPUT_CLEAR_FLOATING_POINT_BUFFER vs_clear_floating_point_buffer(float4 vPosition : POSITION)
{
	VS_OUTPUT_CLEAR_FLOATING_POINT_BUFFER Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	return Out;
}
PS_OUTPUT ps_clear_floating_point_buffer()
{
	PS_OUTPUT Out;
	Out.RGBColor = float4(0.0f, 0.0f, 0.0f, 0.0f);
	return Out;
}
technique clear_floating_point_buffer
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_clear_floating_point_buffer();
		PixelShader = compile PS_PROFILE ps_clear_floating_point_buffer();
	}
}

//---
struct VS_OUTPUT_FONT_X
{
	float4 Pos					: POSITION;
	float4 Color					: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
};

VS_OUTPUT_FONT_X vs_main_no_shadow(float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	VS_OUTPUT_FONT_X Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor + vLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSunDir)) * vSunColor;
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_main_no_shadow(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	Output.RGBColor =  In.Color * tex_col;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

PS_OUTPUT ps_main_no_shadow_season(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
		
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
		tex_col.rgb *= float3(0.9,1.1,0.9);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
		tex_col.rgb *= float3(1.0,1.0,1.0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
		tex_col.rgb *= float3(1.1,0.9,0.9);
	}
	else if ((season > 2.5)) //3= winter
	{
		tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
////
	
	

	Output.RGBColor =  In.Color * tex_col;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



struct VS_OUTPUT_FONT_X_BUMP
{
	float4 Pos					: POSITION;
	//float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float3 SkyDir				: TEXCOORD1;
	float3 SunDir				: TEXCOORD2;
	float4 vColor				: TEXCOORD3;
	float  Fog				    : FOG;
};


VS_OUTPUT_FONT_X_BUMP vs_main_no_shadow_bump(float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL)
{
	VS_OUTPUT_FONT_X_BUMP Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.Tex0 = tc;
	
	Out.SkyDir = mul(TBNMatrix, -vSkyLightDir);
	Out.SunDir = mul(TBNMatrix, -vSunDir);
	Out.vColor = vColor;

	//apply fog
	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	return Out;
}

PS_OUTPUT ps_main_no_shadow_season_bump(VS_OUTPUT_FONT_X_BUMP In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
		
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);
	float3 sky_light_dir = In.SkyDir;
	float3 sun_dir = In.SunDir;
	float4 vColor = In.vColor;
	
	//computation copy from vertex shader
	float4 Out_Color;
	{
		float lighting_factor = 1.0f;
		float4 diffuse_light = vAmbientColor;
		diffuse_light += saturate(dot(normal, sky_light_dir)) * vSkyLightColor * lighting_factor;
		diffuse_light += saturate(dot(normal, sun_dir)) * vSunColor * lighting_factor;
		Out_Color = saturate(vMaterialColor * vColor * diffuse_light);
	}
	
	float4 In_Color = Out_Color;
	
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
		tex_col.rgb *= float3(0.9,1.1,0.9);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
		tex_col.rgb *= float3(1.0,1.0,1.0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
		tex_col.rgb *= float3(1.1,0.9,0.9);
	}
	else if ((season > 2.5)) //3= winter
	{
		tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	

	Output.RGBColor =  In_Color * tex_col;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

PS_OUTPUT ps_simple_no_filtering(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSamplerNoFilter, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	Output.RGBColor =  In.Color * tex_col;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_no_shading(VS_OUTPUT_FONT In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	//Output.RGBColor *= tex2D(DiffuseTextureSamplerNoWrap, In.Tex0);
	Output.RGBColor *= tex2D(MeshTextureSampler, In.Tex0);
	
//	Output.RGBColor = float4(1,0,0,1);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_no_shading_no_alpha(VS_OUTPUT_FONT In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor *= tex2D(MeshTextureSamplerNoFilter, In.Tex0);
	Output.RGBColor.a = 1.0f;
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique diffuse_no_shadow
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_no_shadow();
		PixelShader = compile PS_PROFILE ps_main_no_shadow();
	}
}

technique diffuse_no_shadow_season //Uses gamma 
{
	pass P0
	{
		VertexShader = compile VS_PROFILE  vs_main_no_shadow();
		PixelShader = compile PS_PROFILE ps_main_no_shadow_season();
	}
}

technique diffuse_no_shadow_season_bump //Uses gamma 
{
	pass P0
	{
		// VertexShader = compile VS_PROFILE  vs_main_no_shadow();
		// PixelShader = compile PS_PROFILE ps_main_no_shadow_season();
		VertexShader = compile VS_PROFILE  vs_main_no_shadow_bump();
		PixelShader = compile PS_PROFILE ps_main_no_shadow_season_bump();
	}
}

technique simple_shading //Uses gamma
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_main_no_shadow();
	}
}
technique simple_shading_with_skin //Uses gamma
{
	pass P0
	{
		VertexShader = vs_font_skin_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_main_no_shadow();
	}
}


technique simple_shading_season //Uses gamma
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_main_no_shadow_season();
	}
}

technique simple_shading_no_filter //Uses gamma
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_simple_no_filtering();
	}
}
technique simple_shading_no_filter_with_skin //Uses gamma
{
	pass P0
	{
		VertexShader = vs_font_skin_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_simple_no_filtering();
	}
}
technique no_shading
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_no_shading();
	}
}
technique no_shading_no_alpha
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_no_shading_no_alpha();
	}
}

#endif

///////////////////////////////////////////////
#ifdef UI_SHADERS
PS_OUTPUT ps_font_uniform_color(VS_OUTPUT_FONT In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor.a *= tex2D(FontTextureSampler, In.Tex0).a;
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_font_background(VS_OUTPUT_FONT In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor.a = 1.0f; //In.Color.a;
	Output.RGBColor.rgb = tex2D(FontTextureSampler, In.Tex0).rgb + In.Color.rgb;
	//	Output.RGBColor.rgb += 1.0f - In.Color.a;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_font_outline(VS_OUTPUT_FONT In) 
{ 
	float4 sample = tex2D(FontTextureSampler, In.Tex0);
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor.a = (1.0f - sample.r) + sample.a;
	
	Output.RGBColor.rgb *= sample.a + 0.05f;
	
	Output.RGBColor	= saturate(Output.RGBColor);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique font_uniform_color
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_font_uniform_color();
	}
}
technique font_background
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_font_background();
	}
}
technique font_outline
{
	pass P0
	{
		VertexShader = vs_font_compiled_2_0;
		PixelShader = compile PS_PROFILE ps_font_outline();
	}
}







//////MAP FONT SCRIBBLER
//vs world map labels - ocean names ect

struct VS_OUTPUT_MAP_FONT
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float Map					:TEXCOORD1;
};



VS_OUTPUT_MAP_FONT vs_map_font(float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	VS_OUTPUT_MAP_FONT Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor + vLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSunDir)) * vSunColor;
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	//extra for fading out txt on world map
	float3 view_vec2 = (vCameraPos.xyz - vWorldPos.xyz);
	Out.Map = length(view_vec2);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

//ps world map labels - ocean names ect
PS_OUTPUT ps_map_font(VS_OUTPUT_MAP_FONT In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	Output.RGBColor =  In.Color * tex_col;

	
	//extra for fading out txt on map
	float dist = In.Map;
	dist = saturate(dist/100);
	
	if(dist > 0.4) // if far away
	{
	float alphaval = dist -0.15;
	alphaval *= 1+alphaval;
	alphaval = min(alphaval,0.85);
	Output.RGBColor.a *= saturate(alphaval); //make visible
	}
	else
	{
	Output.RGBColor.a = 0.0;
	}
	
//	Output.RGBColor = float4(1,0,0,1);
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}


technique map_font
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_map_font();
		PixelShader = compile PS_PROFILE ps_map_font();
	}
}






#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef SHADOW_RELATED_SHADERS

struct VS_OUTPUT_SHADOWMAP
{

	float4 Pos          : POSITION;
	float2 Tex0			: TEXCOORD0;
	float  Depth		: TEXCOORD1;
};
VS_OUTPUT_SHADOWMAP vs_main_shadowmap_skin (float4 vPosition : POSITION, float2 tc : TEXCOORD0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	VS_OUTPUT_SHADOWMAP Out;

	float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
	
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Depth = Out.Pos.z/ Out.Pos.w;
	Out.Tex0 = tc;

	return Out;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_SHADOWMAP Out;
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z/Out.Pos.w;
	
	if (1)
	{
		float3 vScreenNormal = mul((float3x3)matWorldViewProj, vNormal); //normal in screen space
		Out.Depth -= vScreenNormal.z * (fShadowBias);
	}

	Out.Tex0 = tc;
	return Out;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap_biased (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_SHADOWMAP Out;
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z/Out.Pos.w;
	
	if (1)
	{
		float3 vScreenNormal = mul((float3x3)matWorldViewProj, vNormal); //normal in screen space
		Out.Depth -= vScreenNormal.z * (fShadowBias);
		
		Out.Pos.z += (0.0025f);	//extra bias!
	}

	Out.Tex0 = tc;
	return Out;
}

PS_OUTPUT ps_main_shadowmap(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	Output.RGBColor.a = tex2D(MeshTextureSampler, In.Tex0).a;
	Output.RGBColor.a -= 0.5f;
	clip(Output.RGBColor.a);
	
	Output.RGBColor.rgb = In.Depth;// + fShadowBias;

	return Output;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap_light(uniform const bool skinning, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,
											float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SHADOWMAP, Out);

	return Out;
}
PS_OUTPUT ps_main_shadowmap_light(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	
	Output.RGBColor = float4(1,0,0,1);
	
	return Output;
}
PS_OUTPUT ps_render_character_shadow(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	Output.RGBColor = 1.0f;
	//!! Output.RGBColor.rgb = In.Depth;
	//!! Output.RGBColor.a = 1.0f;
	return Output;
}

VertexShader vs_main_shadowmap_compiled = compile VS_PROFILE vs_main_shadowmap();
VertexShader vs_main_shadowmap_skin_compiled = compile VS_PROFILE vs_main_shadowmap_skin();

PixelShader ps_main_shadowmap_compiled = compile PS_PROFILE ps_main_shadowmap();
PixelShader ps_main_shadowmap_light_compiled = compile PS_PROFILE ps_main_shadowmap_light();
PixelShader ps_render_character_shadow_compiled = compile PS_PROFILE ps_render_character_shadow();


technique renderdepth
{
	pass P0
	{
		VertexShader = vs_main_shadowmap_compiled;
		PixelShader = ps_main_shadowmap_compiled;
	}
}
technique renderdepth_biased
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_shadowmap_biased();
		PixelShader = ps_main_shadowmap_compiled;
	}
}

technique renderdepthwithskin
{
	pass P0
	{
		VertexShader = vs_main_shadowmap_skin_compiled;
		PixelShader = ps_main_shadowmap_compiled;
	}
}
technique renderdepth_light
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_shadowmap_light(false);
		PixelShader = ps_main_shadowmap_light_compiled;
	}
}
technique renderdepthwithskin_light
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_shadowmap_light(true);
		PixelShader = ps_main_shadowmap_light_compiled;
	}
}

technique render_character_shadow
{
	pass P0
	{
		VertexShader = vs_main_shadowmap_compiled;
		PixelShader = ps_render_character_shadow_compiled;
	}
}
technique render_character_shadow_with_skin
{
	pass P0
	{
		VertexShader = vs_main_shadowmap_skin_compiled;
		PixelShader = ps_render_character_shadow_compiled;
	}
}

//--
float blurred_read_alpha(float2 texCoord)
{
	float3 sample_start = tex2D(CharacterShadowTextureSampler, texCoord).rgb;
	
	static const int SAMPLE_COUNT = 4;
	static const float2 offsets[SAMPLE_COUNT] = {
		-1, 1,
		 1, 1,
		0, 2,
		0, 3,
	};
	
	float blur_amount = saturate(1.0f - texCoord.y);
	blur_amount*=blur_amount;
	float sampleDist = (6.0f / 256.0f) * blur_amount;
	float sample = sample_start;
	
	for (int i = 0; i < SAMPLE_COUNT; i++) {
		float2 sample_pos = texCoord + sampleDist * offsets[i];
		float sample_here = tex2D(CharacterShadowTextureSampler, sample_pos).a;
		sample += sample_here;
	}

	sample /= SAMPLE_COUNT+1;
	return sample;
}
struct VS_OUTPUT_CHARACTER_SHADOW
{
	float4 Pos				    : POSITION;
	float  Fog                  : FOG;
	
	float2 Tex0					: TEXCOORD0;
	float4 Color			    : COLOR0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
};
VS_OUTPUT_CHARACTER_SHADOW vs_character_shadow (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_CHARACTER_SHADOW, Out);
	
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	if (PcfMode != PCF_NONE)
	{
		//shadow mapping variables
		float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal));

		float wNdotSun = max(-0.0001, dot(vWorldN, -vSunDir));
		Out.SunLight = ( wNdotSun) * vSunColor;

		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;
	
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_character_shadow(uniform const int PcfMode, VS_OUTPUT_CHARACTER_SHADOW In)
{ 
	PS_OUTPUT Output;
	
	if (PcfMode == PCF_NONE)
	{
		Output.RGBColor.a = blurred_read_alpha(In.Tex0) * In.Color.a;
	}
	else
	{
		float sun_amount = 0.05f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor.a = saturate(blurred_read_alpha(In.Tex0) * In.Color.a * sun_amount);
	}
	Output.RGBColor.rgb = In.Color.rgb;
	//Output.RGBColor = float4(tex2D(CharacterShadowTextureSampler, In.Tex0).a, 0, 0, 1);

	//!! Output.RGBColor.a *= 0.1f;
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(character_shadow, vs_character_shadow, ps_character_shadow)


PS_OUTPUT ps_character_shadow_new(uniform const int PcfMode, VS_OUTPUT_CHARACTER_SHADOW In)
{ 
	PS_OUTPUT Output;
	
	if (PcfMode == PCF_NONE)
	{
		Output.RGBColor.a = tex2D(CharacterShadowTextureSampler, In.Tex0).r * In.Color.a;
	}
	else
	{
		float sun_amount = 0.05f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor.a = saturate(tex2D(CharacterShadowTextureSampler, In.Tex0).r * In.Color.a * sun_amount);
	}
	Output.RGBColor.rgb = In.Color.rgb;
	//Output.RGBColor = float4(tex2D(CharacterShadowTextureSampler, In.Tex0).a, 0, 0, 1);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(character_shadow_new, vs_character_shadow, ps_character_shadow_new)

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef WATER_SHADERS
struct VS_OUTPUT_WATER
{
	float4 Pos          :  SV_POSITION0;//POSITION;
#if defined (SHADER_MODEL_3)
	// z carries the swell - how far this module's own wave has lifted the vertex, in the
	// units the depth is kept in - and w the distance along the shore the foam's strip is
	// painted against. The fade must NOT have the swell, which is why it rides here and
	// not inside Depth: the waterline is drawn against the resting water on purpose.
	float4 Tex0         : TEXCOORD0;
#else
	float2 Tex0         : TEXCOORD0;
#endif
	float4 LightDir_Alpha	: TEXCOORD1;//light direction for bump
	float4 LightDif		: TEXCOORD2;//light diffuse for bump
	float3 CameraDir	: TEXCOORD3;//camera direction for bump
	float4 PosWater		: TEXCOORD4;//position according to the water camera
	float  Fog          : FOG;
	
	float4 projCoord 	: TEXCOORD5;
#if defined (SHADER_MODEL_3)
	// x is the depth, and yzw are the sun's shadow map coordinates riding in the
	// three components it was never using - the glint asks whether the sun reaches
	// this water, and this structure has no register to spare for the question.
	float4 Depth    	: TEXCOORD6;
#else
	float  Depth    	: TEXCOORD6; 
#endif
	float2 ViewDir		: TEXCOORD7;
#if defined (SHADER_MODEL_3)
	// The way to the camera in tangent space, deliberately NOT normalised: CameraDir beside
	// it is normalised first and interpolated after, which is accurate only while the
	// vertices are close together, and the outer water is hundreds of metres to a quad.
	// Tangent space is constant across flat water, so this offset is linear in the vertex
	// position and interpolates exactly.
	//
	// w is how open this water is - the calmness the engine bakes into the second vertex
	// colour for every module, which the foam uses as a gate. Zero is the carrying default.
	float4 ViewOffset	: TEXCOORD8;
#endif
};
VS_OUTPUT_WATER vs_main_water(float4 vPosition : POSITION, float3 vNormal : NORMAL, float4 vColor : COLOR, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL
#if defined (SHADER_MODEL_3)
									  // The engine bakes how calm this water is into the second vertex colour, for
									  // every module and whatever shaders it carries. Nothing here wrote it and
									  // nothing here needs to; it has simply never been read.
									  , float4 vCalmness : COLOR1
#endif
									  )
{
	VS_OUTPUT_WATER Out = (VS_OUTPUT_WATER) 0;

	//Waves
//	Float WindFactor = 1.0;
	//vPosition.z += ((WindFactor/5)) * sin(1.5* vPosition.y + (1.6 * WindFactor) * time_var);
	//Waves
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	//!Out.Pos = mul(matViewProj, vPosition);
	
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);

	float3 vWorldPos = (float3)mul(matWorld,vPosition);
	float3 point_to_camera_normal = normalize(vCameraPos - vWorldPos);

	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);

	Out.Tex0.xy = tc + texture_offset.xy;

#if defined (SHADER_MODEL_3)
	float wave_height = 0.0f;	// this shader moves nothing: their waves are elsewhere
	// The swell in the units the depth is kept in, so the surf runs up the beach and
	// back with it while the waterline fade stays on the resting water.
	Out.Tex0.z = wave_height * matWorldViewProj._m22 * far_clip_Inv;
	// And the distance along the shore the painted strip repeats against. A fixed
	// diagonal rather than a measured coast direction, which is what Native settled on.
	Out.Tex0.w = dot(vWorldPos.xy, float2(0.77f, 0.64f)) * WATER_FOAM_ALONG_SHORE;
	// Not normalised, and the calmness the engine baked riding in w.
	Out.ViewOffset = float4(mul(TBNMatrix, vCameraPos.xyz - vWorldPos.xyz), vCalmness.r);
#endif

	Out.LightDif = 0; //vAmbientColor;
	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor * vColor;
	totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	if(use_depth_effects) 
	{
		Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
#if defined (SHADER_MODEL_3)
		// The RESTING surface, the wave taken back out of it: the fade wants the water at
		// rest - a waterline drawn against the crest pulses with every one of them - and the
		// foam adds the swell back itself out of Tex0.z. Leaving the wave in here counted it
		// twice in the band, which is most of why the band had teeth.
		//
		// Behind the guard because wave_height is ours: the module's own wave is its line
		// above, and what we read off it exists only where the foam does.
		Out.Depth.x = (Out.Pos.z - wave_height * matWorldViewProj._m22) * far_clip_Inv;
#else
		Out.Depth.x = Out.Pos.z * far_clip_Inv;
#endif
	}
	
	
	
	float3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
    vViewDir = normalize(mul(TBNMatrix, vViewDir));
    // only return viewdir for parallax.
    Out.ViewDir = vViewDir.xy;
	
#if defined (SHADER_MODEL_3)
	// Where this piece of water sits in the sun's own view, so the pixel shader can ask
	// whether anything stands between it and the sun. Outside the branch above, unlike the
	// depth it shares a register with: that one serves the depth effects and this one serves
	// the glint, which is drawn whether those are on or not.
	//
	// No division by w, because the sun projects orthographically and the fourth component
	// is always one - which is also why three components are enough.
	Out.Depth.yzw = mul(matSunViewProj, vPosition).xyz;
#endif

	return Out;
}
PS_OUTPUT ps_main_water( VS_OUTPUT_WATER In, uniform const bool use_high, uniform const bool apply_depth, uniform const bool mud_factor,
						uniform const int PcfMode = PCF_NONE )
{ 
	PS_OUTPUT Output;
	
	const bool rgb_normalmap = false; //!apply_depth;
	
	float3 normal;
	if(rgb_normalmap)
	{
		normal = (2.0f * tex2D(SpecularTextureSampler, In.Tex0.xy).rgb - 1.0f);
	}
	else
	{
		normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy).ag - 1.0f);

		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	}
	
	if(!apply_depth)
	{
		normal = float3(0,0,1);
	}
	
#if defined (SHADER_MODEL_3)
	// Rain stipple. No texture of its own: the normal map is already bound and already
	// sampled, so reading it twice more - small, quick, and the second against the first -
	// gives a dimpled surface for two fetches.
	//
	// Both layers drift the way the weather is going, and they differ from each other, which
	// is what keeps the pair from reading as one sliding texture: different scales, and the
	// second drifting half again as fast, so it passes the first instead of locking to it.
	//
	// A rough sea drowns it without being told to: a small perturbation added to an already
	// steep normal changes little, which is the arithmetic doing for free what a second number
	// would have done badly.
	if (apply_depth && vWse2Rain.x > 0.0f)
	{
		float2 rain_drift = vWse2WeatherDir * (time_var * WATER_RAIN_SPEED);

		float2 rain_a = tex2D(NormalTextureSampler, In.Tex0.xy * WATER_RAIN_SCALE
			+ rain_drift).ag;
		float2 rain_b = tex2D(NormalTextureSampler, In.Tex0.xy * (WATER_RAIN_SCALE * 1.37f)
			+ rain_drift * 1.6f).ag;

		normal.xy += (rain_a + rain_b - 1.0f) * vWse2Rain.x;
		normal = normalize(normal);
	}
#endif

	float NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));
	//float NdotL = saturate(dot(detail_normal, In.LightDir));
	
	//float3 scaledNormal = normalize(normal * float3(0.2f, 0.2f, 1.0f));
	//float light_amount = (0.1f + NdotL) * 0.6f;
	
	float3 vView = normalize(In.CameraDir);
	
	float4 tex;
	if(apply_depth)
	{
		tex = tex2D(ReflectionTextureSampler, (0.25f * normal.xy) + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
	}
	else
	{
		//for objects use env map (they use same texture register)
		tex = tex2D(EnvTextureSampler, (vView - normal).yx * 3.4f);
	}
	INPUT_OUTPUT_GAMMA(tex.rgb);
	
	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	if(mud_factor)
	{
	   Output.RGBColor *= 0.125f;
	}
	
	//float fresnel = saturate( 1 - dot(In.CameraDir + 0.45, normal) ) + 0.01;
	//fresnel = saturate(fresnel * 2);
	// Fresnel term
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);

	if(!apply_depth)
	{
		fresnel = min(fresnel, 0.01f);
	}
	if(mud_factor)
	{
		Output.RGBColor.rgb += lerp( tex.rgb*float3(0.105, 0.175, 0.160)*fresnel, tex.rgb, fresnel);
	}
	else
	{
		Output.RGBColor.rgb += (tex.rgb * fresnel);
	}
	Output.RGBColor.a = 1.0f - 0.3f * In.CameraDir.z;
	
	float vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
	
	if(mud_factor)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	
	//static float3 g_cDownWaterColor = {12.0f/255.0f, 26.0f/255.0f, 36.0f/255.0f};
	//static float3 g_cUpWaterColor   = {33.0f/255.0f, 52.0f/255.0f, 77.0f/255.0f};
	const float3 g_cDownWaterColor = mud_factor ? float3(4.5f/255.0f, 8.0f/255.0f, 6.0f/255.0f) : float3(1.0f/255.0f, 4.0f/255.0f, 6.0f/255.0f);
	const float3 g_cUpWaterColor   = mud_factor ? float3(5.0f/255.0f, 7.0f/255.0f, 7.0f/255.0f) : float3(1.0f/255.0f, 5.0f/255.0f, 10.0f/255.0f);
	
	float3 cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor,  saturate(dot(vView, normal)));

	if(!apply_depth)
	{
		cWaterColor = In.LightDif.xyz;
	}
	
	float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	fog_fresnel_factor *= fog_fresnel_factor;
	fog_fresnel_factor *= fog_fresnel_factor;
	if(!apply_depth)
	{
		fog_fresnel_factor *= 0.1f;
		fog_fresnel_factor += 0.05f;
	}
	Output.RGBColor.rgb += cWaterColor * fog_fresnel_factor;
	
	if(mud_factor)
	{
		Output.RGBColor.rgb += float3(0.022f, 0.02f, 0.005f) * (1.0f - saturate(dot(vView, normal)));
	}
	
	
	if(apply_depth && use_depth_effects) {
	
		float depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
	
		float alpha_factor;
		if((depth+0.0005) < In.Depth.x) {
			alpha_factor = 1;
		}else {
			alpha_factor = saturate(/*max(0, */(depth - In.Depth.x) * 2048);
		}
		
		Output.RGBColor.w *= alpha_factor;
		
		
		//add some alpha to deep areas?
		Output.RGBColor.w += saturate((depth - In.Depth.x) * 32);
		
		
		static const bool use_refraction = true;
		
		if(use_refraction && use_high) {
			float4 coord_start = In.projCoord; //float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.45 + 0.5f * (In.PosWater.y / In.PosWater.w));
			float4 coord_disto = coord_start;
			coord_disto.xy += (normal.xy * saturate(Output.RGBColor.w) * 0.1f);
			float depth_here = tex2D(DepthTextureSampler, coord_disto).r;
			float4 refraction;
			if(depth_here < depth)
				refraction = tex2Dproj(ScreenTextureSampler, coord_disto);
			else
				refraction = tex2Dproj(ScreenTextureSampler, coord_start);
			INPUT_OUTPUT_GAMMA(refraction.rgb);
	
			// Beer's law on the way down and back. The thickness is the one this block has
			// already measured - how far the bottom lies behind the surface along the view - put
			// back into metres, and the absorption per metre is solved by the engine from the
			// same tint and visibility the underwater fog uses.
			//
			// This is the half of "under the water is darker" that the alpha above cannot do:
			// alpha mixes toward one water colour, while absorption takes the colours apart, so
			// two metres of clear water eat more red than blue and the bottom turns.
			float water_thickness = (depth - In.Depth.x) / far_clip_Inv;
			refraction.rgb *= exp(-max(water_thickness, 0.0f) * vWse2WaterAbsorb.rgb);
			Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, refraction.rgb, /*0.145f * fog_fresnel_factor*/ saturate(1.0f - Output.RGBColor.w) * 0.55f);
			if(Output.RGBColor.a>0.1f)
			{
				Output.RGBColor.a *= 1.75f;
			}
			if(mud_factor)
			{
				Output.RGBColor.a *= 1.25f;
			}
		}
#if defined (SHADER_MODEL_3)
		if (bWaterFoam)
		{
			// Surf at the water's edge, shaped by the quantity the waterline is already drawn
			// with: how much water stands in front of the pixel. Read as wet * (1 - wet) it is a
			// RING - zero at the very edge, a peak a few centimetres in, zero again in deeper
			// water - and three things follow from that one shape. The polygon edge of the water
			// mesh cannot show through, because the foam has faded before the mesh ends. The band
			// follows the real waterline at pixel resolution instead of the saw tooth of a vertex
			// band. And whatever stands IN the water - a hull, a post - sits at the outer zero of
			// the ring rather than at its peak, so it gets a hand's width of foam at its own
			// waterline instead of a white outline of itself.
			//
			// Turned upright before it is read: what the depth pass gives is the water standing
			// along the VIEW RAY, so lying the camera down crosses more of it for the same depth.
			// Without the cosine the band widens and slides as the camera moves.
			float view_up = saturate(normalize(In.ViewOffset.xyz).z);
			// What the swell has done to the water line, in widths of the band, and squashed
			// into a ceiling of a fraction of one - see WATER_FOAM_SWELL_MAX for why it cannot be
			// taken whole.
			float swell = In.Tex0.z * view_up * vWse2Foam.x;
			swell = (WATER_FOAM_SWELL_MAX * swell) / (WATER_FOAM_SWELL_MAX + abs(swell));

			float wet_distance = (depth - In.Depth.x) * view_up * vWse2Foam.x - swell;

			// The noise moves the edge rather than dimming it: multiplied in it could only make
			// the band fainter, while shifted it makes the edge wander, and the gaps fall out of
			// the same operation where the shift pushes the ramp below its own foot. Two channels
			// each, because one reads as stripes along the map's grain.
			//
			// And two octaves, because one cannot do both jobs: the fine one roughens the edge,
			// the slow broad one breaks the band into stretches - which is most of the difference
			// between surf and a line drawn along the shore.
			float2 foam_fine = tex2D(NormalTextureSampler, In.Tex0.xy * WATER_FOAM_NOISE_SCALE
				- time_var * WATER_FOAM_NOISE_SPEED).ag;
			float2 foam_broad = tex2D(NormalTextureSampler, In.Tex0.xy * (WATER_FOAM_NOISE_SCALE * 0.27f)
				+ time_var * (WATER_FOAM_NOISE_SPEED * 0.4f)).ag;
			float foam_wander = (foam_fine.x + foam_fine.y) * 0.35f
				+ (foam_broad.x + foam_broad.y) * 0.65f - 1.0f;

			// And the meander, written out of sines rather than fetched. Everything this pass
			// could perturb the shore with is an ART ASSET - the ripple map above is the only
			// noise it has - and an asset magnified to the scale at which a straight run reads
			// as straight stamps ITS shape along the beach instead of breaking ours. A ripple
			// map that happens to be a herringbone paints herringbones on the water line, which
			// is what the frame showed. Three sines carry no shape of their own.
			//
			// Two coordinates, because either alone is degenerate: Tex0.w is distance along a
			// FIXED diagonal, so a shore running along it would get a constant and no meander,
			// while the water's own UV is world XY scaled and a term in each of x and y cannot
			// fail that way. The clock is added to the phase, so the bends drift rather than
			// stand - slowly, these being the shape of the shore and not its ripple.
			float3 meander_phase = float3(In.Tex0.xy * WATER_FOAM_MEANDER_SCALE,
					In.Tex0.w * WATER_FOAM_MEANDER_SHORE)
				+ time_var * float3(0.05f, -0.07f, 0.04f);
			float foam_meander = sin(meander_phase.x) * 0.42f
				+ sin(meander_phase.y * 1.37f) * 0.33f
				+ sin(meander_phase.z) * 0.25f;

			// And all of it goes into the DISTANCE, which is the correction rather than a new
			// knob. Added to foam_edge below it can only raise and lower the whole profile: the
			// band widens and narrows and breaks into stretches - it breathes - while its centre
			// line stays exactly where the terrain drew it, straight segments, square corners and
			// all. Added to the distance it is a shift along the gradient of wet, which on a
			// shore IS a shift across it, and the line meanders.
			float wet = saturate(wet_distance + foam_meander * WATER_FOAM_MEANDER);
			float surf = wet * (1.0f - wet) * 4.0f;

			// And how much surf this stretch of water is allowed at all, measured by the engine
			// when it built the surface: how near the shore, times whether the body is open water
			// rather than a puddle. That is all the vertices are asked for - a gate, not the white
			// itself. Zero is the carrying default: water nobody measured, and every mesh read
			// from a resource, has no second colour.
			float foam_gate = In.ViewOffset.w;

			// The two texture octaves keep the job a shift of the RESULT does better than a
			// shift of the distance, and only that one: the gaps, where the profile is pushed
			// below its own foot and the band stops for a stretch.
			float foam_edge = saturate(surf * foam_gate + foam_wander * 0.45f);

			// And the tile, read in SHORE space rather than world space: across the band the
			// coordinate is the ring itself, so a painted strip lies over it exactly once however
			// wide the band is set.
			float foam_tile = tex2D(FoamTextureSampler,
				float2(In.Tex0.w + time_var * WATER_FOAM_NOISE_SPEED, wet)).a;

			float foam = smoothstep(0.15f, 0.75f, foam_edge) * saturate(foam_tile * 1.6f) * vWse2Foam.y;

			// Foam is water full of air, a white surface scattering back everything that falls on
			// it. None of the three is a number chosen by hand, and at night they are dark together.
			float3 foam_color = vAmbientColor.rgb + vSkyLightColor.rgb + In.LightDif.rgb;

			if (bWaterFoamDebug)
			{
				Output.RGBColor.rgb = foam;
				Output.RGBColor.a = 1.0f;
			}
			else
			{
				Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, foam_color, foam);
				// Opaque where it is white, or the fade would hand the bottom back through it.
				Output.RGBColor.a = max(Output.RGBColor.a, foam);
			}
		}
#endif
	}

	
	//float3 H = normalize(In.LightDir + In.CameraDir); //half vector
	//float4 ColorSpec = fresnel * tex * pow(saturate(dot(H, normalize(normal + float3(normal.xy,0)) )), 100.0f) * In.LightDif;
	//Output.RGBColor.rgb += ColorSpec.rgb;
			
#if defined (SHADER_MODEL_3)
	// The sun's own reflection, as opposed to the sky's. No strength of its own, and that is
	// the point rather than an omission: water reflects about two per cent head on and all of
	// it at a grazing angle, which is exactly what the fresnel above already computes, so the
	// brightness is sun colour times lobe times fresnel and there is no number left to pick
	// wrongly. It needs no night or indoor case either - In.LightDif carries the sun's colour,
	// which the engine makes black indoors and dark at night, so the term puts itself out.
	//
	if (bWaterSunGlint)
	{
		// The exact direction, not the one interpolated from the vertices - see ViewOffset.
		float3 exact_view = normalize(In.ViewOffset.xyz);
		float3 half_vector = normalize(In.LightDir_Alpha.xyz + exact_view);

		// And whether the sun is reaching this water at all. Nothing here ever asked - the
		// sun arrives only as In.LightDif, which is its colour with no shadow term - so a lake
		// went on carrying the sun's path with a wall standing squarely in front of it.
		//
		// Only the glint is shadowed, not the water: what the surface mirrors is the sky, and a
		// lake in the shade of a wall still mirrors it. The sun is the one thing on this
		// surface that an occluder can take away.
		//
		// The texel position is worked out here rather than interpolated, for the reason
		// STANDART_SHADOW_TEXEL_POS gives: a uniform scale commutes with interpolation.
		float sun_amount = 1.0f;

		if (PcfMode != PCF_NONE)
			sun_amount = GetSunAmount(PcfMode, float4(In.Depth.yzw, 1.0f), In.Depth.yz * fShadowMapSize);

		float3 glint = In.LightDif.rgb
			* (pow(saturate(dot(normal, half_vector)), WATER_GLINT_POWER) * fresnel * sun_amount);

		if (bWaterSunGlintDebug)
		{
			// Opaque, or the blend would hand back the scene behind the water and the question
			// would be just as open as before.
			Output.RGBColor.rgb = glint;
			Output.RGBColor.a = 1.0f;
		}
		else
		{
			Output.RGBColor.rgb += glint;
		}
	}
#endif

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = saturate(Output.RGBColor.a)*0.001;
	if(!apply_depth)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
technique watermap
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(false, true, false);
	}
}
technique watermap_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, false);
	}
}
technique watermap_mud
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(false, true, true);
	}
}
technique watermap_mud_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, true);
	}
}
#if defined (SHADER_MODEL_3)
// The shadowed counterparts, as Native has them. The engine picks these by name whenever
// the context casts sun shadows, with no flag on the shader record and no engine change:
// rglTechnique looks for _SHDW and _SHDWNVIDIA beside every technique and falls back to the
// plain one when they are absent, which is what the shader model 2 build does.
technique watermap_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(false, true, false, PCF_DEFAULT);
	}
}
technique watermap_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_EXT ps_main_water(false, true, false, PCF_NVIDIA);
	}
}
technique watermap_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, false, PCF_DEFAULT);
	}
}
technique watermap_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_EXT ps_main_water(true, true, false, PCF_NVIDIA);
	}
}
technique watermap_mud_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(false, true, true, PCF_DEFAULT);
	}
}
technique watermap_mud_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_EXT ps_main_water(false, true, true, PCF_NVIDIA);
	}
}
technique watermap_mud_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, true, PCF_DEFAULT);
	}
}
technique watermap_mud_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_EXT ps_main_water(true, true, true, PCF_NVIDIA);
	}
}
#endif

/*technique watermap_for_objects
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, false);
	}
}*/


////PARALLAX SHADER

//-----

struct VS_OUTPUT_PARALLAX_WATER
{
	float4 Pos          : POSITION; //////////////
#if defined (SHADER_MODEL_3)
	// z carries the swell this module's own wave has put into the vertex, in the units the
	// depth is kept in, and w the distance along the shore the foam's strip is painted
	// against. The waterline fade must NOT have the swell, which is why it rides here.
	float4 Tex0         : TEXCOORD0;
#else
	float2 Tex0         : TEXCOORD0;//////////////////
#endif
	
	float4 LightDir_Alpha	: TEXCOORD1;//light direction for bump
	float4 LightDif		: TEXCOORD2;//light diffuse for bump
	
	float3 ViewDir		: TEXCOORD3; //view dir.z is fresnel
	float3 CameraDir	: TEXCOORD4;//camera direction for bump////////////
	float4 PosWater		: TEXCOORD5;//position according to the water camera//////////////
	
	
	float4 projCoord 	: TEXCOORD6;
#if defined (SHADER_MODEL_3)
	// x is the depth, and yzw are the sun's shadow map coordinates riding in the three
	// components it was never using - the same packing VS_OUTPUT_WATER uses, and for the
	// same reason: eleven vertex outputs of eleven, so what is left is components.
	float4 Depth    	: TEXCOORD7;
#else
	float  Depth    	: TEXCOORD7; 
#endif
	float  Fog          : FOG;///////////////
#if defined (SHADER_MODEL_3)
	// The way to the camera in tangent space, NOT normalised - see the same member on
	// VS_OUTPUT_WATER - and in w the calmness the engine bakes into the second vertex
	// colour, which the foam uses as a gate.
	float4 ViewOffset	: TEXCOORD8;
#endif
};


VS_OUTPUT_PARALLAX_WATER vs_parallax_water(float4 vPosition : POSITION, float3 vNormal : NORMAL, float4 vColor : COLOR, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL
#if defined (SHADER_MODEL_3)
									  // Baked by the engine for every module; never read here before.
									  , float4 vCalmness : COLOR1
#endif
									  )
{
#if defined (SHADER_MODEL_3)
	// Their wave runs above; this remembers where the vertex started so the
	// difference can be taken below. Not one of their lines is touched.
	float wse2_rest_z = vPosition.z;
#endif
	VS_OUTPUT_PARALLAX_WATER Out = (VS_OUTPUT_PARALLAX_WATER) 0;

	
	
	//CUSTOM TIME VARIABLE - SET BY PHAIK
	float Timer = GetTimer(1.0f);
	
	//WAVE INFORMATION - SET BY PHAIK
	float4 WaveInfo = GetWaveInfo();
		float2 Amplitude = WaveInfo.xy;
		float2 Period = WaveInfo.zw;
	
	//INITIAL WAVE ORIGIN - SET BY PHAIK	
	float4 Origin = GetWaveOrigin();

	// Waves on y axis
  // vPosition.z = ((vPosition.z + Amplitude.y * sin(Period.y *  vPosition.y + Timer)) + Origin.y); //
   vPosition.z = (vPosition.z + Amplitude.y * sin((Period.y *  vPosition.y) + Timer) + Origin.y); //
   // Waves on x axis
  // vPosition.z = ((vPosition.z + Amplitude.x * sin(Period.x *  vPosition.x + Timer)) + Origin.x); //
   vPosition.z = (vPosition.z + Amplitude.x * sin((Period.x *  vPosition.x) + Timer) + Origin.x); //
	//OVERALL SEA LEVEL
   vPosition.z = vPosition.z + Origin.z;
	
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	
	
	
	//!Out.Pos = mul(matViewProj, vPosition);
	
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);

	#if defined (SHADER_MODEL_3)
	float wave_height = vPosition.z - wse2_rest_z;
#endif
	float3 vWorldPos = (float3)mul(matWorld,vPosition);
	float3 point_to_camera_normal = normalize(vCameraPos - vWorldPos);

	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);

#if defined (SHADER_MODEL_3)
	Out.Tex0.z = wave_height * matWorldViewProj._m22 * far_clip_Inv;
	Out.Tex0.w = dot(vWorldPos.xy, float2(0.77f, 0.64f)) * WATER_FOAM_ALONG_SHORE;
	Out.ViewOffset = float4(mul(TBNMatrix, vCameraPos.xyz - vWorldPos.xyz), vCalmness.r);
#endif
	
	
	//insert from parallax shader
	float3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	
    float fresnel = 1-(saturate(dot(vViewDir, vWorldN)));
    fresnel*=fresnel+0.1h;
  
    //Out.ViewDir.z = vPosition.x; //view dir.z is fresnel
    // yay for TBN space
    vViewDir = normalize(mul(TBNMatrix, vViewDir));
    // only return viewdir for parallax.
    Out.ViewDir.xy = vViewDir.xy;
	 
	Out.Tex0.xy = tc * 1.75;

	Out.LightDif = 0; //vAmbientColor;
	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor * vColor;
	totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	if(use_depth_effects) 
	{
		Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
#if defined (SHADER_MODEL_3)
		// The RESTING surface, the wave taken back out of it: the fade wants the water at
		// rest - a waterline drawn against the crest pulses with every one of them - and the
		// foam adds the swell back itself out of Tex0.z. Leaving the wave in here counted it
		// twice in the band, which is most of why the band had teeth.
		//
		// Behind the guard because wave_height is ours: the module's own wave is its line
		// above, and what we read off it exists only where the foam does.
		Out.Depth.x = (Out.Pos.z - wave_height * matWorldViewProj._m22) * far_clip_Inv;
#else
		Out.Depth.x = Out.Pos.z * far_clip_Inv;
#endif
	}
	
	
	float3 view_vector = (vCameraPos.xyz - vWorldPos.xyz);
	//Out.Depth.y = length(view_vector);
	
	
#if defined (SHADER_MODEL_3)
	// Where this water sits in the sun's own view, so the pixel shader can ask whether
	// anything stands between it and the sun. Outside the depth effects branch, unlike the
	// depth it shares a register with: that one serves those effects and this one serves the
	// glint, which is drawn whether they are on or not.
	//
	// No division by w: the sun projects orthographically, so the fourth component is always
	// one - which is also why three components are enough.
	Out.Depth.yzw = mul(matSunViewProj, vPosition).xyz;
#endif

	return Out;
}

	

PS_OUTPUT ps_parallax_water( VS_OUTPUT_PARALLAX_WATER In, uniform const bool use_high, uniform const bool apply_depth, uniform const bool mud_factor,
							uniform const int PcfMode = PCF_NONE )
{ 
	PS_OUTPUT Output;
	
	const bool rgb_normalmap = false; //!apply_depth;
	
//SHADER VALUES/CONTSNTS
	In.Tex0.xy = In.Tex0.xy*0.5;

	float Timer = GetTimer(1.0f);

	float time_variable = 0.5*time_var;//Timer;//
	float2 TexOffsetA =In.Tex0.xy;
	float2 TexOffsetB =In.Tex0.xy;
	
	
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.ViewDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 5.0);//0.04;
     float bias = (factor * -2.5f);//-0.02; 

	//PARALLAX TEX A
	TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
	float height = tex2D(MeshTextureSampler, TexOffsetA).a;
	//height *= sin(0.5*time_variable + 10*In.Tex0.x);
	float offset = height * volume + bias;
	
	//PARALLAX TEX B
	TexOffsetB = float2(In.Tex0.x + (0.15*time_variable),In.Tex0.y+ (0.25*time_variable));
	float height2 = tex2D(SpecularTextureSampler, TexOffsetB).a;
	float offset2 = (height2) * (0.5*volume) + (0.5*bias);
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.xy += offset * viewVec.xy;
	In.Tex0.xy += offset2 * viewVec.xy;
	}
//PARALLAX END
	
	
	
	
//NORMAL CALCULATED (USING PARALLAXED TEX COORDS)
	float3 normal;
	float3 normal2;
	if(rgb_normalmap)
	{
		normal = (2.0f * tex2D(Diffuse2Sampler, In.Tex0.xy).rgb - 1.0f);
	}
	else
	{   //Normalmap A
		TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
		normal.xy = (2.0f * tex2D(Diffuse2Sampler, TexOffsetA).ag - 1.0f);
		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
		
		//Normalmap b
		TexOffsetB = float2(In.Tex0.x,In.Tex0.y+ (0.25*time_variable));// + (0.15*time_variable)
		normal2.xy = (2.0f * tex2D(NormalTextureSampler, TexOffsetB).ag - 1.0f);
		normal2.z = sqrt(1.0f - dot(normal2.xy, normal2.xy));
		
		normal = lerp (normal,normal2,0.35);
	}
	
	if(!apply_depth)
	{
		normal = float3(0,0,1);
	}
//END NORMAL CALCULATIONS
	
	
	
//CALCULATE LIGHT (USING NORMALS & PARA ABOVE)
	float NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));
	
	float3 vView = normalize(In.CameraDir);
	
	float4 tex;
	if(apply_depth)
	{
		tex = tex2D(ReflectionTextureSampler, (0.25f * normal.xy) + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
	}
	else
	{
		//for objects use env map (they use same texture register)
		tex = tex2D(EnvTextureSampler, (vView - normal).yx * 3.4f);
	}
	
	INPUT_OUTPUT_GAMMA(tex.rgb);
	
	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	if(mud_factor)
	{
	   Output.RGBColor *= 0.125f;
	}
	
	//float fresnel = saturate( 1 - dot(In.CameraDir + 0.45, normal) ) + 0.01;
	//fresnel = saturate(fresnel * 2);
	// Fresnel term
#if defined (SHADER_MODEL_3)
	// Rain stipple, read from the normal map this shader already has bound. Two octaves
	// drifting the way the weather goes, the second half again as fast so the pair does not
	// read as one sliding texture. A rough sea drowns it by arithmetic rather than by a gate.
	if (apply_depth && vWse2Rain.x > 0.0f)
	{
		float2 rain_drift = vWse2WeatherDir * (time_var * WATER_RAIN_SPEED);

		float2 rain_a = tex2D(Diffuse2Sampler, In.Tex0.xy * WATER_RAIN_SCALE
			+ rain_drift).ag;
		float2 rain_b = tex2D(Diffuse2Sampler, In.Tex0.xy * (WATER_RAIN_SCALE * 1.37f)
			+ rain_drift * 1.6f).ag;

		normal.xy += (rain_a + rain_b - 1.0f) * vWse2Rain.x;
		normal = normalize(normal);
	}
#endif

	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel* fresnel * fresnel * fresnel * fresnel);
	//fresnel *= 0.95;
	
	//float fresnel_b = saturate(fresnel);
	//fresnel_b = saturate(pow(fresnel_b,(0.08*In.Depth.y)));
	
	//fresnel = lerp(fresnel,fresnel_b,0.5);
	
	//whether to correct fresnel for dist or not?
	//add foam? non textur4ed just white?
	//rate of wave movement
	// add wind parameters
	
	if(!apply_depth)
	{
		fresnel = min(fresnel, 0.01f);
	}
	if(mud_factor)
	{
		Output.RGBColor.rgb += lerp( tex.rgb*float3(0.105, 0.175, 0.160)*fresnel, tex.rgb, fresnel);
	}
	else
	{
		Output.RGBColor.rgb += (tex.rgb * fresnel);
	}
	Output.RGBColor.a = 1.0f - 0.3f * In.CameraDir.z;
	
	float vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
	
	if(mud_factor)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	
	//static float3 g_cDownWaterColor = {12.0f/255.0f, 26.0f/255.0f, 36.0f/255.0f};
	//static float3 g_cUpWaterColor   = {33.0f/255.0f, 52.0f/255.0f, 77.0f/255.0f};
	const float3 g_cDownWaterColor = mud_factor ? float3(4.5f/255.0f, 8.0f/255.0f, 6.0f/255.0f) : float3(1.0f/255.0f, 4.0f/255.0f, 6.0f/255.0f);
	const float3 g_cUpWaterColor   = mud_factor ? float3(5.0f/255.0f, 7.0f/255.0f, 7.0f/255.0f) : float3(1.0f/255.0f, 5.0f/255.0f, 10.0f/255.0f);
	
	float3 cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor,  saturate(dot(vView, normal)));

	if(!apply_depth)
	{
		cWaterColor = In.LightDif.xyz;
	}
	
	float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	fog_fresnel_factor *= fog_fresnel_factor;
	fog_fresnel_factor *= fog_fresnel_factor;
	if(!apply_depth)
	{
		fog_fresnel_factor *= 0.1f;
		fog_fresnel_factor += 0.05f;
	}
	Output.RGBColor.rgb += cWaterColor * fog_fresnel_factor;
	
	if(mud_factor)
	{
		Output.RGBColor.rgb += float3(0.022f, 0.02f, 0.005f) * (1.0f - saturate(dot(vView, normal)));
	}
	
	
	if(apply_depth && use_depth_effects) {
	
		float depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
	
		float alpha_factor;
		if((depth+0.0005) < In.Depth.x) {
			alpha_factor = 1;
		}else {
			alpha_factor = saturate(/*max(0, */(depth - In.Depth.x) * 2048);
		}
		
		Output.RGBColor.w *= alpha_factor;
		
		
		//add some alpha to deep areas?
		Output.RGBColor.w += saturate((depth - In.Depth.x) * 32);
		
		
		static const bool use_refraction = true;
		
		if(use_refraction && use_high) {
			float4 coord_start = In.projCoord; //float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.45 + 0.5f * (In.PosWater.y / In.PosWater.w));
			float4 coord_disto = coord_start;
			coord_disto.xy += (normal.xy * saturate(Output.RGBColor.w) * 0.1f);
			float depth_here = tex2D(DepthTextureSampler, coord_disto).r;
			float4 refraction;
			if(depth_here < depth)
				refraction = tex2Dproj(ScreenTextureSampler, coord_disto);
			else
				refraction = tex2Dproj(ScreenTextureSampler, coord_start);
			INPUT_OUTPUT_GAMMA(refraction.rgb);
	
			// Beer's law on the way down and back, over the thickness this block has already
			// measured. Alpha mixes toward one water colour; absorption takes the colours apart.
			float water_thickness = (depth - In.Depth.x) / far_clip_Inv;
			refraction.rgb *= exp(-max(water_thickness, 0.0f) * vWse2WaterAbsorb.rgb);
			Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, refraction.rgb, /*0.145f * fog_fresnel_factor*/ saturate(1.0f - Output.RGBColor.w) * 0.55f);
			if(Output.RGBColor.a>0.1f)
			{
				Output.RGBColor.a *= 1.75f;
			}
			if(mud_factor)
			{
				Output.RGBColor.a *= 1.25f;
			}
		}
#if defined (SHADER_MODEL_3)
		if (bWaterFoam)
		{
			// The same ring as on the scene water: wet * (1 - wet), zero at the very edge, a peak
			// a few centimetres in, zero again in deeper water - so the mesh edge cannot show
			// through and a hull sits at the outer zero rather than at the peak. Turned upright
			// first, because the depth pass measures along the view ray.
			float view_up = saturate(normalize(In.ViewOffset.xyz).z);
			// What the swell has done to the water line, in widths of the band, and squashed
			// into a ceiling of a fraction of one - see WATER_FOAM_SWELL_MAX for why it cannot be
			// taken whole.
			float swell = In.Tex0.z * view_up * vWse2Foam.x;
			swell = (WATER_FOAM_SWELL_MAX * swell) / (WATER_FOAM_SWELL_MAX + abs(swell));

			float wet_distance = (depth - In.Depth.x) * view_up * vWse2Foam.x - swell;

			// The noise moves the edge rather than dimming it: multiplied in it could only make
			// the band fainter, while shifted it makes the edge wander, and the gaps fall out of
			// the same operation where the shift pushes the ramp below its own foot. Two channels
			// each, because one reads as stripes along the map's grain.
			//
			// And two octaves, because one cannot do both jobs: the fine one roughens the edge,
			// the slow broad one breaks the band into stretches - which is most of the difference
			// between surf and a line drawn along the shore.
			float2 foam_fine = tex2D(NormalTextureSampler, In.Tex0.xy * WATER_FOAM_NOISE_SCALE
				- time_var * WATER_FOAM_NOISE_SPEED).ag;
			float2 foam_broad = tex2D(NormalTextureSampler, In.Tex0.xy * (WATER_FOAM_NOISE_SCALE * 0.27f)
				+ time_var * (WATER_FOAM_NOISE_SPEED * 0.4f)).ag;
			float foam_wander = (foam_fine.x + foam_fine.y) * 0.35f
				+ (foam_broad.x + foam_broad.y) * 0.65f - 1.0f;

			// And the meander, written out of sines rather than fetched. Everything this pass
			// could perturb the shore with is an ART ASSET - the ripple map above is the only
			// noise it has - and an asset magnified to the scale at which a straight run reads
			// as straight stamps ITS shape along the beach instead of breaking ours. A ripple
			// map that happens to be a herringbone paints herringbones on the water line, which
			// is what the frame showed. Three sines carry no shape of their own.
			//
			// Two coordinates, because either alone is degenerate: Tex0.w is distance along a
			// FIXED diagonal, so a shore running along it would get a constant and no meander,
			// while the water's own UV is world XY scaled and a term in each of x and y cannot
			// fail that way. The clock is added to the phase, so the bends drift rather than
			// stand - slowly, these being the shape of the shore and not its ripple.
			float3 meander_phase = float3(In.Tex0.xy * WATER_FOAM_MEANDER_SCALE,
					In.Tex0.w * WATER_FOAM_MEANDER_SHORE)
				+ time_var * float3(0.05f, -0.07f, 0.04f);
			float foam_meander = sin(meander_phase.x) * 0.42f
				+ sin(meander_phase.y * 1.37f) * 0.33f
				+ sin(meander_phase.z) * 0.25f;

			// And all of it goes into the DISTANCE, which is the correction rather than a new
			// knob. Added to foam_edge below it can only raise and lower the whole profile: the
			// band widens and narrows and breaks into stretches - it breathes - while its centre
			// line stays exactly where the terrain drew it, straight segments, square corners and
			// all. Added to the distance it is a shift along the gradient of wet, which on a
			// shore IS a shift across it, and the line meanders.
			float wet = saturate(wet_distance + foam_meander * WATER_FOAM_MEANDER);
			float surf = wet * (1.0f - wet) * 4.0f;

			// And how much surf this stretch of water is allowed at all, measured by the engine
			// when it built the surface: how near the shore, times whether the body is open water
			// rather than a puddle. That is all the vertices are asked for - a gate, not the white
			// itself. Zero is the carrying default: water nobody measured, and every mesh read
			// from a resource, has no second colour.
			float foam_gate = In.ViewOffset.w;

			// The two texture octaves keep the job a shift of the RESULT does better than a
			// shift of the distance, and only that one: the gaps, where the profile is pushed
			// below its own foot and the band stops for a stretch.
			float foam_edge = saturate(surf * foam_gate + foam_wander * 0.45f);

			float foam_tile = tex2D(FoamTextureSampler,
				float2(In.Tex0.w + time_var * WATER_FOAM_NOISE_SPEED, wet)).a;

			float foam = smoothstep(0.15f, 0.75f, foam_edge) * saturate(foam_tile * 1.6f) * vWse2Foam.y;

			float3 foam_color = vAmbientColor.rgb + vSkyLightColor.rgb + In.LightDif.rgb;

			if (bWaterFoamDebug)
			{
				Output.RGBColor.rgb = foam;
				Output.RGBColor.a = 1.0f;
			}
			else
			{
				Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, foam_color, foam);
				Output.RGBColor.a = max(Output.RGBColor.a, foam);
			}
		}
#endif
	}

	
	//float3 H = normalize(In.LightDir + In.CameraDir); //half vector
	//float4 ColorSpec = fresnel * tex * pow(saturate(dot(H, normalize(normal + float3(normal.xy,0)) )), 100.0f) * In.LightDif;
	//Output.RGBColor.rgb += ColorSpec.rgb;
			
#if defined (SHADER_MODEL_3)
	// The sun's own reflection. No strength of its own: the fresnel above already says how
	// much this surface returns, so brightness is sun colour times lobe times fresnel. Not
	// shadowed by the module's own _SHDW techniques, which it declared and never wired:
	// the argument stood in a comment beside each of them.
	if (bWaterSunGlint)
	{
		float3 exact_view = normalize(In.ViewOffset.xyz);
		float3 half_vector = normalize(In.LightDir_Alpha.xyz + exact_view);

		// And whether the sun reaches this water at all. Only the glint is shadowed, not the
		// water: what the surface mirrors is the sky, and a lake in the shade of a wall still
		// mirrors it. The sun is the one thing here an occluder can take away.
		float sun_amount = 1.0f;

		if (PcfMode != PCF_NONE)
			sun_amount = GetSunAmount(PcfMode, float4(In.Depth.yzw, 1.0f), In.Depth.yz * fShadowMapSize);

		float3 glint = In.LightDif.rgb
			* (pow(saturate(dot(normal, half_vector)), WATER_GLINT_POWER) * fresnel * sun_amount);

		if (bWaterSunGlintDebug)
		{
			Output.RGBColor.rgb = glint;
			Output.RGBColor.a = 1.0f;
		}
		else
		{
			Output.RGBColor.rgb += glint;
		}
	}
#endif

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = saturate(Output.RGBColor.a);
	if(!apply_depth)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}	
	



VS_OUTPUT_PARALLAX_WATER vs_outer_terrain_water(float4 vPosition : POSITION, float3 vNormal : NORMAL, float4 vColor : COLOR, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL
#if defined (SHADER_MODEL_3)
									  // Baked by the engine for every module; never read here before.
									  , float4 vCalmness : COLOR1
#endif
									  )
{
#if defined (SHADER_MODEL_3)
	// Their wave runs above; this remembers where the vertex started so the
	// difference can be taken below. Not one of their lines is touched.
	float wse2_rest_z = vPosition.z;
#endif
	VS_OUTPUT_PARALLAX_WATER Out = (VS_OUTPUT_PARALLAX_WATER) 0;

//	float WindFactor = GetWindAmount(1.50f);
	
	
	vPosition.z = vPosition.z+ 2.7;
	
	/*if(WindFactor > (1.6*1.50))
	{
	vPosition.z = vPosition.z- (WindFactor*0.20);
	}
	
	// Waves on y axis (move in direction of texture "waves" movement
	float ZPosA = vPosition.z + ((WindFactor/5)*vColor.r) * sin(4*  -vPosition.y + time_var); // actual movement waves	
	float ZPosB = vPosition.z + ((WindFactor/5)*vColor.r) * sin(4*  -vPosition.y + 0.5 + time_var); // actual movement waves		
	vPosition.z = max(ZPosA,ZPosB); //merges two waves so that they basically form an elongated sine wave
	
	// Waves on x axis (move in direction of texture "waves" movement
	vPosition.z = vPosition.z + ((WindFactor/5)*vColor.r) * sin(4*  -vPosition.x + time_var); // actual movement waves	
*/
	
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	//!Out.Pos = mul(matViewProj, vPosition);
	
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);

	#if defined (SHADER_MODEL_3)
	float wave_height = vPosition.z - wse2_rest_z;
#endif
	float3 vWorldPos = (float3)mul(matWorld,vPosition);
	float3 point_to_camera_normal = normalize(vCameraPos - vWorldPos);

	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);

#if defined (SHADER_MODEL_3)
	Out.Tex0.z = wave_height * matWorldViewProj._m22 * far_clip_Inv;
	Out.Tex0.w = dot(vWorldPos.xy, float2(0.77f, 0.64f)) * WATER_FOAM_ALONG_SHORE;
	Out.ViewOffset = float4(mul(TBNMatrix, vCameraPos.xyz - vWorldPos.xyz), vCalmness.r);
#endif
	
	
	//insert from parallax shader
	float3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	
    float fresnel = 1-(saturate(dot(vViewDir, vWorldN)));
    fresnel*=fresnel+0.1h;
  
    //Out.ViewDir.z = vPosition.x; //view dir.z is fresnel
    // yay for TBN space
    vViewDir = normalize(mul(TBNMatrix, vViewDir));
    // only return viewdir for parallax.
    Out.ViewDir.xy = vViewDir.xy;
	 
	Out.Tex0.xy = tc;

	Out.LightDif = 0; //vAmbientColor;
	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor * vColor;
	totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	if(use_depth_effects) 
	{
		Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
#if defined (SHADER_MODEL_3)
		// The RESTING surface, the wave taken back out of it: the fade wants the water at
		// rest - a waterline drawn against the crest pulses with every one of them - and the
		// foam adds the swell back itself out of Tex0.z. Leaving the wave in here counted it
		// twice in the band, which is most of why the band had teeth.
		//
		// Behind the guard because wave_height is ours: the module's own wave is its line
		// above, and what we read off it exists only where the foam does.
		Out.Depth.x = (Out.Pos.z - wave_height * matWorldViewProj._m22) * far_clip_Inv;
#else
		Out.Depth.x = Out.Pos.z * far_clip_Inv;
#endif
	}
	
	
	float3 view_vector = (vCameraPos.xyz - vWorldPos.xyz);
	//Out.Depth.y = length(view_vector);
	
	
#if defined (SHADER_MODEL_3)
	// Where this water sits in the sun's own view, so the pixel shader can ask whether
	// anything stands between it and the sun. Outside the depth effects branch, unlike the
	// depth it shares a register with: that one serves those effects and this one serves the
	// glint, which is drawn whether they are on or not.
	//
	// No division by w: the sun projects orthographically, so the fourth component is always
	// one - which is also why three components are enough.
	Out.Depth.yzw = mul(matSunViewProj, vPosition).xyz;
#endif

	return Out;
}


	
PS_OUTPUT ps_parallax_water2( VS_OUTPUT_PARALLAX_WATER In, uniform const bool use_high, uniform const bool apply_depth, uniform const bool mud_factor,
							uniform const int PcfMode = PCF_NONE )
{ 
	PS_OUTPUT Output;
	
	const bool rgb_normalmap = false; //!apply_depth;
	
//SHADER VALUES/CONTSNTS
	In.Tex0.xy = In.Tex0.xy*0.5;


	float time_variable = 0.5*time_var;
	float2 TexOffsetA =In.Tex0.xy;
	float2 TexOffsetB =In.Tex0.xy;
	
	
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.ViewDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float bias = (factor * -2.5f);//-0.02; 
     float volume = (factor * 5.0);//0.04;

	//PARALLAX TEX A
	TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
	float height = tex2D(MeshTextureSampler, TexOffsetA).a;
	//height *= sin(0.5*time_variable + 10*In.Tex0.x);
	float offset = height * volume + bias;
	
	//PARALLAX TEX B
	TexOffsetB = float2(In.Tex0.x + (0.15*time_variable),In.Tex0.y+ (0.25*time_variable));
	float height2 = tex2D(SpecularTextureSampler, TexOffsetB).a;
	float offset2 = (height2) * (0.5*volume) + (0.5*bias);
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.xy += offset * viewVec.xy;
	In.Tex0.xy += offset2 * viewVec.xy;
	}
//PARALLAX END
	
	
	
	
//NORMAL CALCULATED (USING PARALLAXED TEX COORDS)
	float3 normal;
	float3 normal2;
	if(rgb_normalmap)
	{
		normal = (2.0f * tex2D(Diffuse2Sampler, In.Tex0.xy).rgb - 1.0f);
	}
	else
	{   //Normalmap A
		TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
		normal.xy = (2.0f * tex2D(Diffuse2Sampler, TexOffsetA).ag - 1.0f);
		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
		
		//Normalmap b
		TexOffsetB = float2(In.Tex0.x,In.Tex0.y+ (0.25*time_variable));// + (0.15*time_variable)
		normal2.xy = (2.0f * tex2D(NormalTextureSampler, TexOffsetB).ag - 1.0f);
		normal2.z = sqrt(1.0f - dot(normal2.xy, normal2.xy));
		
		normal = lerp (normal,normal2,0.35);
	}
	
	if(!apply_depth)
	{
		normal = float3(0,0,1);
	}
//END NORMAL CALCULATIONS
	
	
	
//CALCULATE LIGHT (USING NORMALS & PARA ABOVE)
	float NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));
	
	float3 vView = normalize(In.CameraDir);
	
	float4 tex;
	if(apply_depth)
	{
		tex = tex2D(ReflectionTextureSampler, (0.25f * normal.xy) + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
	}
	else
	{
		//for objects use env map (they use same texture register)
		tex = tex2D(EnvTextureSampler, (vView - normal).yx * 3.4f);
	}
	
	INPUT_OUTPUT_GAMMA(tex.rgb);
	
	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	if(mud_factor)
	{
	   Output.RGBColor *= 0.125f;
	}
	
	//float fresnel = saturate( 1 - dot(In.CameraDir + 0.45, normal) ) + 0.01;
	//fresnel = saturate(fresnel * 2);
	// Fresnel term
#if defined (SHADER_MODEL_3)
	// Rain stipple, read from the normal map this shader already has bound. Two octaves
	// drifting the way the weather goes, the second half again as fast so the pair does not
	// read as one sliding texture. A rough sea drowns it by arithmetic rather than by a gate.
	if (apply_depth && vWse2Rain.x > 0.0f)
	{
		float2 rain_drift = vWse2WeatherDir * (time_var * WATER_RAIN_SPEED);

		float2 rain_a = tex2D(Diffuse2Sampler, In.Tex0.xy * WATER_RAIN_SCALE
			+ rain_drift).ag;
		float2 rain_b = tex2D(Diffuse2Sampler, In.Tex0.xy * (WATER_RAIN_SCALE * 1.37f)
			+ rain_drift * 1.6f).ag;

		normal.xy += (rain_a + rain_b - 1.0f) * vWse2Rain.x;
		normal = normalize(normal);
	}
#endif

	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel* fresnel * fresnel * fresnel * fresnel);
	//fresnel *= 0.95;
	
	//float fresnel_b = saturate(fresnel);
	//fresnel_b = saturate(pow(fresnel_b,(0.08*In.Depth.y)));
	
	//fresnel = lerp(fresnel,fresnel_b,0.5);
	
	//whether to correct fresnel for dist or not?
	//add foam? non textur4ed just white?
	//rate of wave movement
	// add wind parameters
	
	if(!apply_depth)
	{
		fresnel = min(fresnel, 0.01f);
	}
	if(mud_factor)
	{
		Output.RGBColor.rgb += lerp( tex.rgb*float3(0.105, 0.175, 0.160)*fresnel, tex.rgb, fresnel);
	}
	else
	{
		Output.RGBColor.rgb += (tex.rgb * fresnel);
	}
	Output.RGBColor.a = 1.0f - 0.3f * In.CameraDir.z;
	
	float vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
	
	if(mud_factor)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	
	//static float3 g_cDownWaterColor = {12.0f/255.0f, 26.0f/255.0f, 36.0f/255.0f};
	//static float3 g_cUpWaterColor   = {33.0f/255.0f, 52.0f/255.0f, 77.0f/255.0f};
	const float3 g_cDownWaterColor = mud_factor ? float3(4.5f/255.0f, 8.0f/255.0f, 6.0f/255.0f) : float3(1.0f/255.0f, 4.0f/255.0f, 6.0f/255.0f);
	const float3 g_cUpWaterColor   = mud_factor ? float3(5.0f/255.0f, 7.0f/255.0f, 7.0f/255.0f) : float3(1.0f/255.0f, 5.0f/255.0f, 10.0f/255.0f);
	
	float3 cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor,  saturate(dot(vView, normal)));

	if(!apply_depth)
	{
		cWaterColor = In.LightDif.xyz;
	}
	
	float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	fog_fresnel_factor *= fog_fresnel_factor;
	fog_fresnel_factor *= fog_fresnel_factor;
	if(!apply_depth)
	{
		fog_fresnel_factor *= 0.1f;
		fog_fresnel_factor += 0.05f;
	}
	Output.RGBColor.rgb += cWaterColor * fog_fresnel_factor;
	
	if(mud_factor)
	{
		Output.RGBColor.rgb += float3(0.022f, 0.02f, 0.005f) * (1.0f - saturate(dot(vView, normal)));
	}
	
	
	if(apply_depth && use_depth_effects) {
	
		float depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
	
		float alpha_factor;
		if((depth+0.0005) < In.Depth.x) {
			alpha_factor = 1;
		}else {
			alpha_factor = saturate(/*max(0, */(depth - In.Depth.x) * 2048);
		}
		
		Output.RGBColor.w *= alpha_factor;
		
		
		//add some alpha to deep areas?
		Output.RGBColor.w += saturate((depth - In.Depth.x) * 32);
		
		
		static const bool use_refraction = true;
		
		if(use_refraction && use_high) {
			float4 coord_start = In.projCoord; //float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.45 + 0.5f * (In.PosWater.y / In.PosWater.w));
			float4 coord_disto = coord_start;
			coord_disto.xy += (normal.xy * saturate(Output.RGBColor.w) * 0.1f);
			float depth_here = tex2D(DepthTextureSampler, coord_disto).r;
			float4 refraction;
			if(depth_here < depth)
				refraction = tex2Dproj(ScreenTextureSampler, coord_disto);
			else
				refraction = tex2Dproj(ScreenTextureSampler, coord_start);
			INPUT_OUTPUT_GAMMA(refraction.rgb);
	
			// Beer's law on the way down and back, over the thickness this block has already
			// measured. Alpha mixes toward one water colour; absorption takes the colours apart.
			float water_thickness = (depth - In.Depth.x) / far_clip_Inv;
			refraction.rgb *= exp(-max(water_thickness, 0.0f) * vWse2WaterAbsorb.rgb);
			Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, refraction.rgb, /*0.145f * fog_fresnel_factor*/ saturate(1.0f - Output.RGBColor.w) * 0.55f);
			if(Output.RGBColor.a>0.1f)
			{
				Output.RGBColor.a *= 1.75f;
			}
			if(mud_factor)
			{
				Output.RGBColor.a *= 1.25f;
			}
		}
#if defined (SHADER_MODEL_3)
		if (bWaterFoam)
		{
			// The same ring as on the scene water: wet * (1 - wet), zero at the very edge, a peak
			// a few centimetres in, zero again in deeper water - so the mesh edge cannot show
			// through and a hull sits at the outer zero rather than at the peak. Turned upright
			// first, because the depth pass measures along the view ray.
			float view_up = saturate(normalize(In.ViewOffset.xyz).z);
			// What the swell has done to the water line, in widths of the band, and squashed
			// into a ceiling of a fraction of one - see WATER_FOAM_SWELL_MAX for why it cannot be
			// taken whole.
			float swell = In.Tex0.z * view_up * vWse2Foam.x;
			swell = (WATER_FOAM_SWELL_MAX * swell) / (WATER_FOAM_SWELL_MAX + abs(swell));

			float wet_distance = (depth - In.Depth.x) * view_up * vWse2Foam.x - swell;

			// The noise moves the edge rather than dimming it: multiplied in it could only make
			// the band fainter, while shifted it makes the edge wander, and the gaps fall out of
			// the same operation where the shift pushes the ramp below its own foot. Two channels
			// each, because one reads as stripes along the map's grain.
			//
			// And two octaves, because one cannot do both jobs: the fine one roughens the edge,
			// the slow broad one breaks the band into stretches - which is most of the difference
			// between surf and a line drawn along the shore.
			float2 foam_fine = tex2D(NormalTextureSampler, In.Tex0.xy * WATER_FOAM_NOISE_SCALE
				- time_var * WATER_FOAM_NOISE_SPEED).ag;
			float2 foam_broad = tex2D(NormalTextureSampler, In.Tex0.xy * (WATER_FOAM_NOISE_SCALE * 0.27f)
				+ time_var * (WATER_FOAM_NOISE_SPEED * 0.4f)).ag;
			float foam_wander = (foam_fine.x + foam_fine.y) * 0.35f
				+ (foam_broad.x + foam_broad.y) * 0.65f - 1.0f;

			// And the meander, written out of sines rather than fetched. Everything this pass
			// could perturb the shore with is an ART ASSET - the ripple map above is the only
			// noise it has - and an asset magnified to the scale at which a straight run reads
			// as straight stamps ITS shape along the beach instead of breaking ours. A ripple
			// map that happens to be a herringbone paints herringbones on the water line, which
			// is what the frame showed. Three sines carry no shape of their own.
			//
			// Two coordinates, because either alone is degenerate: Tex0.w is distance along a
			// FIXED diagonal, so a shore running along it would get a constant and no meander,
			// while the water's own UV is world XY scaled and a term in each of x and y cannot
			// fail that way. The clock is added to the phase, so the bends drift rather than
			// stand - slowly, these being the shape of the shore and not its ripple.
			float3 meander_phase = float3(In.Tex0.xy * WATER_FOAM_MEANDER_SCALE,
					In.Tex0.w * WATER_FOAM_MEANDER_SHORE)
				+ time_var * float3(0.05f, -0.07f, 0.04f);
			float foam_meander = sin(meander_phase.x) * 0.42f
				+ sin(meander_phase.y * 1.37f) * 0.33f
				+ sin(meander_phase.z) * 0.25f;

			// And all of it goes into the DISTANCE, which is the correction rather than a new
			// knob. Added to foam_edge below it can only raise and lower the whole profile: the
			// band widens and narrows and breaks into stretches - it breathes - while its centre
			// line stays exactly where the terrain drew it, straight segments, square corners and
			// all. Added to the distance it is a shift along the gradient of wet, which on a
			// shore IS a shift across it, and the line meanders.
			float wet = saturate(wet_distance + foam_meander * WATER_FOAM_MEANDER);
			float surf = wet * (1.0f - wet) * 4.0f;

			// And how much surf this stretch of water is allowed at all, measured by the engine
			// when it built the surface: how near the shore, times whether the body is open water
			// rather than a puddle. That is all the vertices are asked for - a gate, not the white
			// itself. Zero is the carrying default: water nobody measured, and every mesh read
			// from a resource, has no second colour.
			float foam_gate = In.ViewOffset.w;

			// The two texture octaves keep the job a shift of the RESULT does better than a
			// shift of the distance, and only that one: the gaps, where the profile is pushed
			// below its own foot and the band stops for a stretch.
			float foam_edge = saturate(surf * foam_gate + foam_wander * 0.45f);

			float foam_tile = tex2D(FoamTextureSampler,
				float2(In.Tex0.w + time_var * WATER_FOAM_NOISE_SPEED, wet)).a;

			float foam = smoothstep(0.15f, 0.75f, foam_edge) * saturate(foam_tile * 1.6f) * vWse2Foam.y;

			float3 foam_color = vAmbientColor.rgb + vSkyLightColor.rgb + In.LightDif.rgb;

			if (bWaterFoamDebug)
			{
				Output.RGBColor.rgb = foam;
				Output.RGBColor.a = 1.0f;
			}
			else
			{
				Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, foam_color, foam);
				Output.RGBColor.a = max(Output.RGBColor.a, foam);
			}
		}
#endif
	}

	
	//float3 H = normalize(In.LightDir + In.CameraDir); //half vector
	//float4 ColorSpec = fresnel * tex * pow(saturate(dot(H, normalize(normal + float3(normal.xy,0)) )), 100.0f) * In.LightDif;
	//Output.RGBColor.rgb += ColorSpec.rgb;
			
#if defined (SHADER_MODEL_3)
	// The sun's own reflection. No strength of its own: the fresnel above already says how
	// much this surface returns, so brightness is sun colour times lobe times fresnel. Not
	// shadowed by the module's own _SHDW techniques, which it declared and never wired:
	// the argument stood in a comment beside each of them.
	if (bWaterSunGlint)
	{
		float3 exact_view = normalize(In.ViewOffset.xyz);
		float3 half_vector = normalize(In.LightDir_Alpha.xyz + exact_view);

		// And whether the sun reaches this water at all. Only the glint is shadowed, not the
		// water: what the surface mirrors is the sky, and a lake in the shade of a wall still
		// mirrors it. The sun is the one thing here an occluder can take away.
		float sun_amount = 1.0f;

		if (PcfMode != PCF_NONE)
			sun_amount = GetSunAmount(PcfMode, float4(In.Depth.yzw, 1.0f), In.Depth.yz * fShadowMapSize);

		float3 glint = In.LightDif.rgb
			* (pow(saturate(dot(normal, half_vector)), WATER_GLINT_POWER) * fresnel * sun_amount);

		if (bWaterSunGlintDebug)
		{
			Output.RGBColor.rgb = glint;
			Output.RGBColor.a = 1.0f;
		}
		else
		{
			Output.RGBColor.rgb += glint;
		}
	}
#endif

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = saturate(Output.RGBColor.a);
	if(!apply_depth)
	{
		Output.RGBColor.a = 1.0f;
	}
	
	
	//Output.RGBColor.a = 0.3f;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}	
	
	
	
	
	
	
	
	
	
	
	
	
	
	








VertexShader vs_parallax_water_compiled_PCF_NONE = compile VS_PROFILE vs_parallax_water(); //(PCF_NONE);
VertexShader vs_parallax_water_compiled_PCF_DEFAULT = compile VS_PROFILE vs_parallax_water(); //(PCF_DEFAULT);
VertexShader vs_parallax_water_compiled_PCF_NVIDIA = compile VS_PROFILE_EXT vs_parallax_water(); //(PCF_NVIDIA);


technique parallax_water
{
	pass P0
	{
		VertexShader = vs_parallax_water_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_parallax_water(false, true, false, PCF_NONE);
	}
}
technique parallax_water_SHDW
{
	pass P0
	{
		VertexShader = vs_parallax_water_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_parallax_water(true, true, false, PCF_DEFAULT);
	}
}
technique parallax_water_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_parallax_water_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_parallax_water(true, true, false, PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(parallax_water, 0, 1, 0, 0, 0)




VertexShader vs_outer_terrain_water_compiled_PCF_NONE = compile VS_PROFILE vs_outer_terrain_water(); //(PCF_NONE);
VertexShader vs_outer_terrain_water_compiled_PCF_DEFAULT = compile VS_PROFILE vs_outer_terrain_water(); //(PCF_DEFAULT);
VertexShader vs_outer_terrain_water_compiled_PCF_NVIDIA = compile VS_PROFILE_EXT vs_outer_terrain_water(); //(PCF_NVIDIA);


technique outer_terrain_water
{
	pass P0
	{
		VertexShader = vs_outer_terrain_water_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_parallax_water2(false, true, false, PCF_NONE);
	}
}
technique outer_terrain_water_SHDW
{
	pass P0
	{
		VertexShader = vs_outer_terrain_water_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_parallax_water2(true, true, false, PCF_DEFAULT);
	}
}
technique outer_terrain_water_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_outer_terrain_water_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_parallax_water2(true, true, false, PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(outer_terrain_water, 0, 1, 0, 0, 0)










#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef SKYBOX_SHADERS

struct VS_OUTPUT_SKYBOX
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float VertHeight				: TEXCOORD1;
};

PS_OUTPUT ps_skybox_shading(VS_OUTPUT_SKYBOX In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	
	Output.RGBColor *= tex2D(MeshTextureSampler, In.Tex0);

	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

PS_OUTPUT ps_skybox_shading_new(uniform bool use_hdr, VS_OUTPUT_SKYBOX In) 
{ 
	PS_OUTPUT Output;
	
	if(use_hdr) {
		
		Output.RGBColor =  In.Color;
		Output.RGBColor *= tex2D(Diffuse2Sampler, In.Tex0);
		
		// expand to floating point.. (RGBE)
		float2 scaleBias = float2(vSpecularColor.x, vSpecularColor.y);
		
		//float exFactor16 = dot(tex2D(MeshTextureSampler, In.Tex0).rgb, 0.25);	//fake.
		float exFactor16 = tex2D(EnvTextureSampler, In.Tex0).r;
		float exFactor8 = floor(exFactor16*255)/255;
		Output.RGBColor.rgb *= exp2(exFactor16 * scaleBias.x + scaleBias.y);
		
		//Output.RGBColor.rgb = tex2D(EnvTextureSampler, In.Tex0);
		
	}else {
		//switch to old style
		Output.RGBColor =  In.Color;
		float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
		INPUT_TEX_GAMMA(tex_col.rgb);
		Output.RGBColor *= tex_col;
	}
	
	Output.RGBColor.a = 1;
	
	//gamma correct?
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	if(In.Color.a == 0.0f)
	{
		Output.RGBColor.rgb = saturate(Output.RGBColor.rgb);
	}
	
	//worldmap sea level bit
	if(In.VertHeight < 150.0) //if vert is below sea level
	Output.RGBColor.rgb *= saturate((In.VertHeight+7)*0.1);
	//
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VS_OUTPUT_SKYBOX vs_skybox(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_SKYBOX Out;
	//float4 RotatedPos = vPosition;
	//RotatedPos.xy = rotatevector(vPosition.xy, time_var*0.4);//
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.VertHeight = vPosition.z;
	Out.Pos.z = Out.Pos.w;

	float3 P = vPosition; //position in view space

	//La Grandmaster movement
	//float2 Texcoor = tc;
	//Texcoor.x += (time_var * 0.001);	
	//La Grandmaster movement end
	
	Out.Tex0 = tc;//Texcoor;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	P.z *= 0.2f;
	float d = length(P);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	Out.Color.a = (vWorldPos.z < -10.0f) ? 0.0f : 1.0f;
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VertexShader vs_skybox_compiled = compile VS_PROFILE vs_skybox();

technique skybox
{
	pass P0
	{
		VertexShader = vs_skybox_compiled;
		PixelShader = compile PS_PROFILE ps_skybox_shading();
	}
}

technique skybox_new
{
	pass P0
	{
		VertexShader = vs_skybox_compiled;
		PixelShader = compile PS_PROFILE ps_skybox_shading_new(false);
	}
}

technique skybox_new_HDR
{
	pass P0
	{
		VertexShader = vs_skybox_compiled;
		PixelShader = compile PS_PROFILE ps_skybox_shading_new(true);
	}
}
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef STANDART_RELATED_SHADER //these are going to be same with standart!

struct VS_OUTPUT
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
#if defined (SHADER_MODEL_3)
	// The bind pose position for the blood decals. A register of its own, not a packing:
	// this structure uses five of its ten and has the room, and a whole float keeps the
	// position out of the half precision the Napoleonic Wars copy writes its interpolators
	// in. Written only when use_blood, so the pixel shader of the techniques that draw the
	// static world is byte for byte what it was. Their VERTEX shader is not quite: the
	// member is zeroed with the rest of the structure whether it is used or not, which is
	// one mov, measured - 61 instructions to 62, 138 to 140. One interpolator's worth of
	// zero on a family that draws 69, 16 and 86 materials; the alternative was a third
	// component in a half register, and a bind pose wants float.
	float3 BindPos				: TEXCOORD4;
#endif
};

VS_OUTPUT vs_main(uniform const int PcfMode, uniform const bool UseSecondLight, uniform const bool use_blood, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT, Out);

#if defined (SHADER_MODEL_3)
	// vPosition is the bind pose already: it is what skinning_deform consumes below and what
	// the engine measured the hit against, so nothing is computed or sent for it.
	if (use_blood)
		Out.BindPos = vPosition.xyz;
#endif

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space


	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT vs_main_Instanced(uniform const int PcfMode, uniform const bool UseSecondLight, uniform const bool use_blood, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1,
							 //instance data:
						   float3   vInstanceData0 : TEXCOORD1,
						   float3   vInstanceData1 : TEXCOORD2,
						   float3   vInstanceData2 : TEXCOORD3,
						   float3   vInstanceData3 : TEXCOORD4)
{
	INITIALIZE_OUTPUT(VS_OUTPUT, Out);

#if defined (SHADER_MODEL_3)
	// vPosition is the bind pose already: it is what skinning_deform consumes below and what
	// the engine measured the hit against, so nothing is computed or sent for it.
	if (use_blood)
		Out.BindPos = vPosition.xyz;
#endif

	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);
	
	//-- Out.Pos = mul(matWorldViewProj, vPosition);
    Out.Pos = mul(matWorldOfInstance, float4(vPosition.xyz, 1.0f));
    Out.Pos = mul(matViewProj, Out.Pos);

	float4 vWorldPos = (float4)mul(matWorldOfInstance,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorldOfInstance, vNormal)); //normal in world space

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float4 P = mul(matView, vWorldPos); //position in view space
	float d = length(P.xyz);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


PS_OUTPUT ps_main(VS_OUTPUT In, uniform const int PcfMode, uniform const bool use_blood)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float sun_amount = 1.0f; 
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	SHARPEN_ALPHA_TEST(Output.RGBColor.a);

#if defined (SHADER_MODEL_3)
	// The stain the lit family has taken since the decals were built, on the one shader of
	// the agent that never read it. Three of this shader's five techniques are the agent's -
	// diffuse_dynamic, its instanced twin and skin_diffuse - and they are where the costume
	// materials, the armour at its second level of detail, the shields and the riding horses
	// are drawn. The other two draw the static world and compile without any of this.
	//
	// After the gamma and before the fog, where ps_main_standart has it, so one stain is the
	// same shade whichever shader drew the surface under it.
	if (use_blood && iWse2BloodHitCount > 0)
	{
		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(In.BindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VertexShader vs_main_compiled_PCF_NONE_true = compile VS_PROFILE vs_main(PCF_NONE, true, false);
VertexShader vs_main_compiled_PCF_DEFAULT_true = compile VS_PROFILE vs_main(PCF_DEFAULT, true, false);
VertexShader vs_main_compiled_PCF_NVIDIA_true = compile VS_PROFILE_EXT vs_main(PCF_NVIDIA, true, false);

VertexShader vs_main_compiled_PCF_NONE_false = compile VS_PROFILE vs_main(PCF_NONE, false, false);

VertexShader vs_main_compiled_PCF_DEFAULT_false = compile VS_PROFILE vs_main(PCF_DEFAULT, false, false);
VertexShader vs_main_compiled_PCF_NVIDIA_false = compile VS_PROFILE_EXT vs_main(PCF_NVIDIA, false, false);

PixelShader ps_main_compiled_PCF_NONE = compile PS_PROFILE ps_main(PCF_NONE, false);
PixelShader ps_main_compiled_PCF_DEFAULT = compile PS_PROFILE ps_main(PCF_DEFAULT, false);
PixelShader ps_main_compiled_PCF_NVIDIA = compile PS_PROFILE_EXT ps_main(PCF_NVIDIA, false);

#if defined (SHADER_MODEL_3)
// Blood is a model 3 feature, so the variants that carry it exist only there. Under model 2
// these names are the plain shaders, which keeps that build byte for byte: an effect with six
// more objects in it is a different file even when every object in it is unchanged.
#define WSE2_AGENT_BLOOD true
VertexShader vs_main_compiled_PCF_NONE_blood = compile VS_PROFILE vs_main(PCF_NONE, false, true);
VertexShader vs_main_compiled_PCF_DEFAULT_blood = compile VS_PROFILE vs_main(PCF_DEFAULT, false, true);
VertexShader vs_main_compiled_PCF_NVIDIA_blood = compile VS_PROFILE_EXT vs_main(PCF_NVIDIA, false, true);
PixelShader ps_main_compiled_PCF_NONE_blood = compile PS_PROFILE ps_main(PCF_NONE, true);
PixelShader ps_main_compiled_PCF_DEFAULT_blood = compile PS_PROFILE ps_main(PCF_DEFAULT, true);
PixelShader ps_main_compiled_PCF_NVIDIA_blood = compile PS_PROFILE_EXT ps_main(PCF_NVIDIA, true);
#else
#define WSE2_AGENT_BLOOD false
#define vs_main_compiled_PCF_NONE_blood vs_main_compiled_PCF_NONE_false
#define vs_main_compiled_PCF_DEFAULT_blood vs_main_compiled_PCF_DEFAULT_false
#define vs_main_compiled_PCF_NVIDIA_blood vs_main_compiled_PCF_NVIDIA_false
#define ps_main_compiled_PCF_NONE_blood ps_main_compiled_PCF_NONE
#define ps_main_compiled_PCF_DEFAULT_blood ps_main_compiled_PCF_DEFAULT
#define ps_main_compiled_PCF_NVIDIA_blood ps_main_compiled_PCF_NVIDIA
#endif



technique diffuse
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NONE_true;
		PixelShader = ps_main_compiled_PCF_NONE;
	}
}
technique diffuse_SHDW
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_DEFAULT_true;
		PixelShader = ps_main_compiled_PCF_DEFAULT;
	}
}
technique diffuse_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NVIDIA_true;
		PixelShader = ps_main_compiled_PCF_NVIDIA;
	}
}
DEFINE_LIGHTING_TECHNIQUE(diffuse, 0, 0, 0, 0, 0)

technique diffuse_dynamic
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NONE_blood;
		PixelShader = ps_main_compiled_PCF_NONE_blood;
	}
}
technique diffuse_dynamic_SHDW
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_DEFAULT_blood;
		PixelShader = ps_main_compiled_PCF_DEFAULT_blood;
	}
}
technique diffuse_dynamic_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NVIDIA_blood;
		PixelShader = ps_main_compiled_PCF_NVIDIA_blood;
	}
}
DEFINE_LIGHTING_TECHNIQUE(diffuse_dynamic, 0, 0, 0, 0, 0)


technique diffuse_dynamic_Instanced
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_Instanced(PCF_NONE, false, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_NONE_blood;
	}
}

technique diffuse_dynamic_Instanced_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_Instanced(PCF_DEFAULT, false, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_DEFAULT_blood;
	}
}

technique diffuse_dynamic_Instanced_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_Instanced(PCF_NVIDIA, false, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_NVIDIA_blood;
	}
}

technique envmap_metal
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NONE_true;
		PixelShader = ps_main_compiled_PCF_NONE;
	}
}
technique envmap_metal_SHDW
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_DEFAULT_true;
		PixelShader = ps_main_compiled_PCF_DEFAULT;
	}
}
technique envmap_metal_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_compiled_PCF_NVIDIA_true;
		PixelShader = ps_main_compiled_PCF_NVIDIA;
	}
}
DEFINE_LIGHTING_TECHNIQUE(envmap_metal, 0, 0, 0, 0, 0)






struct VS_OUTPUT_ICON_SEASONAL
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float4 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float4 WorldPos		: TEXCOORD4;
};

VS_OUTPUT_ICON_SEASONAL vs_main_icon_seasonal(uniform const int PcfMode, uniform const bool UseSecondLight, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_ICON_SEASONAL, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	
	
	

	Out.Tex0.xy = tc;
	
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
	Out.Tex0.w = vWorldPos.x;

	

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




PS_OUTPUT ps_main_icon_seasonal(VS_OUTPUT_ICON_SEASONAL In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(Diffuse2Sampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	float4 tex_col_snow = tex2D(MeshTextureSampler, In.Tex0);
	float snow_amount = tex2D(SpecularTextureSampler, In.Tex0.xy).a;
	

	float season = GetSeason();
	float height = In.Tex0.z;
	if (season > 2.5) //3= winter
	{
	
	height *= 2;
	height += 1;
	}
	else
	{
	height *=1;
	}
	
	snow_amount = saturate(height * (snow_amount) - 1.5f);
	float snow_present = tex2D(NormalTextureSampler, In.Tex0).r;
	snow_amount *= snow_present;
	tex_col = lerp(tex_col,tex_col_snow,snow_amount);

	
	float sun_amount = 1.0f; 
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



VertexShader vs_main_icon_seasonal_compiled_PCF_NONE_true = compile VS_PROFILE vs_main_icon_seasonal(PCF_NONE, true);
VertexShader vs_main_icon_seasonal_compiled_PCF_DEFAULT_true = compile VS_PROFILE vs_main_icon_seasonal(PCF_DEFAULT, true);
VertexShader vs_main_icon_seasonal_compiled_PCF_NVIDIA_true = compile VS_PROFILE_EXT vs_main_icon_seasonal(PCF_NVIDIA, true);

PixelShader ps_main_icon_seasonal_compiled_PCF_NONE = compile PS_PROFILE ps_main_icon_seasonal(PCF_NONE);
PixelShader ps_main_icon_seasonal_compiled_PCF_DEFAULT = compile PS_PROFILE ps_main_icon_seasonal(PCF_DEFAULT);
PixelShader ps_main_icon_seasonal_compiled_PCF_NVIDIA = compile PS_PROFILE_EXT ps_main_icon_seasonal(PCF_NVIDIA);



technique diffuse_icon_seasonal
{
	pass P0
	{
		VertexShader = vs_main_icon_seasonal_compiled_PCF_NONE_true;
		PixelShader = ps_main_icon_seasonal_compiled_PCF_NONE;
	}
}
technique diffuse_icon_seasonal_SHDW
{
	pass P0
	{
		VertexShader = vs_main_icon_seasonal_compiled_PCF_DEFAULT_true;
		PixelShader = ps_main_icon_seasonal_compiled_PCF_DEFAULT;
	}
}
technique diffuse_icon_seasonal_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_icon_seasonal_compiled_PCF_NVIDIA_true;
		PixelShader = ps_main_icon_seasonal_compiled_PCF_NVIDIA;
	}
}
DEFINE_LIGHTING_TECHNIQUE(diffuse_icon_seasonal, 0, 0, 0, 0, 0)






struct VS_OUTPUT_SEA_FOAM
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float4 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float4 WorldPos		: TEXCOORD4;
};

VS_OUTPUT_SEA_FOAM vs_main_sea_foam(uniform const int PcfMode, uniform const bool UseSecondLight, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SEA_FOAM, Out);

	
	
		//CUSTOM TIME VARIABLE - SET BY PHAIK
	float Timer = GetTimer(1.0f);
	
	//WAVE INFORMATION - SET BY PHAIK
	float4 WaveInfo = GetWaveInfo();
		float2 Amplitude = WaveInfo.xy;
		float2 Period = WaveInfo.zw;
	
	//INITIAL WAVE ORIGIN - SET BY PHAIK	
	float4 Origin = GetWaveOrigin();

	// Waves on y axis
  // vPosition.z = ((vPosition.z + Amplitude.y * sin(Period.y *  vPosition.y + Timer)) + Origin.y); //
   vPosition.z = (vPosition.z + Amplitude.y * sin((Period.y *  vPosition.y) + Timer) + Origin.y); //
   // Waves on x axis
  // vPosition.z = ((vPosition.z + Amplitude.x * sin(Period.x *  vPosition.x + Timer)) + Origin.x); //
   vPosition.z = (vPosition.z + Amplitude.x * sin((Period.x *  vPosition.x) + Timer) + Origin.x); //
	//OVERALL SEA LEVEL
   vPosition.z = vPosition.z + Origin.z;
	
	Out.Pos = mul(matWorldViewProj, vPosition);


	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	
	
	

	Out.Tex0.xy = tc;
	
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
	Out.Tex0.w = vWorldPos.x;

	

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




PS_OUTPUT ps_main_sea_foam(VS_OUTPUT_SEA_FOAM In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	
	
	float sun_amount = 1.0f; 
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



VertexShader vs_main_sea_foam_compiled_PCF_NONE_true = compile VS_PROFILE vs_main_sea_foam(PCF_NONE, true);
VertexShader vs_main_sea_foam_compiled_PCF_DEFAULT_true = compile VS_PROFILE vs_main_sea_foam(PCF_DEFAULT, true);
VertexShader vs_main_sea_foam_compiled_PCF_NVIDIA_true = compile VS_PROFILE_EXT vs_main_sea_foam(PCF_NVIDIA, true);

PixelShader ps_main_sea_foam_compiled_PCF_NONE = compile PS_PROFILE ps_main_sea_foam(PCF_NONE);
PixelShader ps_main_sea_foam_compiled_PCF_DEFAULT = compile PS_PROFILE ps_main_sea_foam(PCF_DEFAULT);
PixelShader ps_main_sea_foam_compiled_PCF_NVIDIA = compile PS_PROFILE_EXT ps_main_sea_foam(PCF_NVIDIA);



technique diffuse_sea_foam
{
	pass P0
	{
		VertexShader = vs_main_sea_foam_compiled_PCF_NONE_true;
		PixelShader = ps_main_sea_foam_compiled_PCF_NONE;
	}
}
technique diffuse_sea_foam_SHDW
{
	pass P0
	{
		VertexShader = vs_main_sea_foam_compiled_PCF_DEFAULT_true;
		PixelShader = ps_main_sea_foam_compiled_PCF_DEFAULT;
	}
}
technique diffuse_sea_foam_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_sea_foam_compiled_PCF_NVIDIA_true;
		PixelShader = ps_main_sea_foam_compiled_PCF_NVIDIA;
	}
}
DEFINE_LIGHTING_TECHNIQUE(diffuse_sea_foam, 0, 0, 0, 0, 0)






//-----
struct VS_OUTPUT_BUMP
{
	float4 Pos					: POSITION;
	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float3 SunLightDir			: TEXCOORD1;//sun light dir in pixel coordinates
	float3 SkyLightDir			: TEXCOORD2;//light diffuse for bump
	float4 PointLightDir		: TEXCOORD3;//light ambient for bump
	float4 ShadowTexCoord		: TEXCOORD4;
	float2 ShadowTexelPos		: TEXCOORD5;
	float  Fog					: FOG;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_BUMP vs_main_bump (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0, float4 vPointLightDir : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;


	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	if (PcfMode != PCF_NONE)
	{	
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.SunLightDir = mul(TBNMatrix, -vSunDir);
	Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
#if defined (SHADER_MODEL_3)
	if (bStaticMeshPointLights && iLightPointCount > 0)
	{
		const int light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[light_index] - vWorldPos.xyz;
		float LD = dot(point_to_light, point_to_light);
		float atten = saturate(1.0f / LD) * point_light_window(LD, vLightRangeSqInv[light_index]);

		// Tangent space, like SunLightDir above, because that is the space the normal read
		// out of the map lives in. The baked channel is not transformed at all, which is why
		// a baked lamp has never agreed with the bumps it was supposed to be lighting.
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light)) * atten;
	}
	else
#endif
	{
	Out.PointLightDir.rgb = 2.0f * vPointLightDir.rgb - 1.0f;
	}
	Out.PointLightDir.a = vPointLightDir.a;
	#endif
	
	Out.VertexColor = vVertexColor;
	
	//STR: note that these are not in TBN space.. (used for fresnel only..)
	Out.ViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	//Out.ViewDir = mul(TBNMatrix, Out.ViewDir);

	Out.WorldNormal = vWorldN;
	//Out.WorldNormal = mul(TBNMatrix, Out.WorldNormal);

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}
PS_OUTPUT ps_main_bump( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
	
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	
	/*
	const bool use_detail_normalmap = debug_vector.z > 1.0f;
	if(use_detail_normalmap)
	{
		float3 detail_normal = tex2D(Diffuse2Sampler, In.Tex0*debug_vector.y).rgb;
		//normal = lerp(normal, detail_normal, debug_vector.z);
		//normal = normalize(normal);
		
		float3x3 normal_frame; 
		normal_frame[2] = normal;
		normal_frame[1] = float3(0,1,0);
		normal_frame[0] = cross(normal_frame[1], normal_frame[2]);
		//normal_frame[0] = normalize(normal_frame[0]);
		normal_frame[1] = cross(normal_frame[2], normal_frame[0]);
		
		normal = mul(detail_normal, normal_frame);
	}
	*/

	if (PcfMode != PCF_NONE)
	{
		float sun_amount = 0.03f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount))) * vSunColor;
	}
	else
	{
		total_light += saturate(dot(In.SunLightDir.xyz, normal.xyz)) * vSunColor;
	}
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	OUTPUT_GAMMA(Output.RGBColor.rgb);

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_main_bump_simple( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
/*-	//Parallax mapping:
	//float viewVec_len = length(In.ViewDir);
	//float3 viewVec = In.ViewDir / viewVec_len;
	float3 viewVec = normalize(In.ViewDir);
	{
		float2 plxCoeffs = float2(0.04, -0.02) * debug_vector.w;
		float height = tex2D(NormalTextureSampler, In.Tex0).a;
		float offset = height * plxCoeffs.x + plxCoeffs.y;
		In.Tex0 = In.Tex0 + offset * viewVec.xy;
	}
*/
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);

	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount * sun_amount))) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	
	
	float fresnel = 1-(saturate(dot( In.ViewDir, In.WorldNormal)));
	//-float fresnel = 1-(saturate(dot( viewVec, In.WorldNormal)));

	// Output.RGBColor.rgb *= fresnel; 
	Output.RGBColor.rgb *= max(0.6,fresnel*fresnel+0.1); 
	
	Output.RGBColor.rgb = OUTPUT_GAMMA(Output.RGBColor.rgb);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}


PS_OUTPUT ps_main_bump_season( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
/*-	//Parallax mapping:
	//float viewVec_len = length(In.ViewDir);
	//float3 viewVec = In.ViewDir / viewVec_len;
	float3 viewVec = normalize(In.ViewDir);
	{
		float2 plxCoeffs = float2(0.04, -0.02) * debug_vector.w;
		float height = tex2D(NormalTextureSampler, In.Tex0).a;
		float offset = height * plxCoeffs.x + plxCoeffs.y;
		In.Tex0 = In.Tex0 + offset * viewVec.xy;
	}
*/
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);

	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount * sun_amount))) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
	tex_col.rgb *= float3(0.9,1.1,0.9);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col.rgb *= float3(1.0,1.0,1.0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col.rgb *= float3(1.1,0.9,0.9);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
////
	
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	
	
	float fresnel = 1-(saturate(dot( In.ViewDir, In.WorldNormal)));
	//-float fresnel = 1-(saturate(dot( viewVec, In.WorldNormal)));

	// Output.RGBColor.rgb *= fresnel; 
	Output.RGBColor.rgb *= max(0.6,fresnel*fresnel+0.1); 
	
	Output.RGBColor.rgb = OUTPUT_GAMMA(Output.RGBColor.rgb);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



PS_OUTPUT ps_main_bump_simple_multitex( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	float4 tex_col2 = tex2D(Diffuse2Sampler, In.Tex0 * uv_2_scale);
	
	float4 multi_tex_col = tex_col;
	float inv_alpha = (1.0f - In.VertexColor.a);
	multi_tex_col.rgb *= inv_alpha;
	multi_tex_col.rgb += tex_col2.rgb * In.VertexColor.a;
	
	//!!
	INPUT_TEX_GAMMA(multi_tex_col.rgb);

	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);

	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount)) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	//	Output.RGBColor *= vMaterialColor;
	

	
	Output.RGBColor *= multi_tex_col;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	Output.RGBColor.a *= In.PointLightDir.a;
	
	
	float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalize(In.WorldNormal))));
	// Output.RGBColor.rgb *= fresnel; 
	Output.RGBColor.rgb *= max(0.6,fresnel*fresnel+0.1); 
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}








const float2 TreeAmplitude = float2(0.9,1);
const float2 TreePeriod = float2(0.025,100);
const float tree_rate = float(1.5);

VS_OUTPUT_BUMP vs_main_bump_bark (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0, float4 vPointLightDir : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP, Out);

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	if(tc.y < 0.90)
	{
	float timer_variable = tree_rate * time_var;
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	//(1-tc.y)+0.2 //1 at highest point, 0 at lowest -  ( +0.2)
	//saturate(pow((1-tc.y)+0.2,3)); //factor effects conrtast
	

	float treeamp = (saturate(pow((1-tc.y)+0.2,2))) * TreeAmplitude.x;
	treeamp *= WindFactor;
	//treeamp = lerp(TreeAmplitude.x,treeamp,float4(mul(matWorldViewProj, vPosition)).z);
	vPosition.x = vPosition.x + treeamp * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	
	vPosition.x = vPosition.x + treeamp * sin((TreePeriod.x * 0.5)  * WorldPosition.x + (0.2*timer_variable)); //
	vPosition.y = vPosition.y + treeamp * sin((TreePeriod.x * 0.76)  * WorldPosition.x + (1.1*timer_variable)); //
	
	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	//vPosition.z = vPosition.z + TreeAmplitude.x * sin(TreePeriod.x *  WorldPosition.x + timer_variable); //
	}
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	if (PcfMode != PCF_NONE)
	{	
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.SunLightDir = mul(TBNMatrix, -vSunDir);
	Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
#if defined (SHADER_MODEL_3)
	if (bStaticMeshPointLights && iLightPointCount > 0)
	{
		const int light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[light_index] - vWorldPos.xyz;
		float LD = dot(point_to_light, point_to_light);
		float atten = saturate(1.0f / LD) * point_light_window(LD, vLightRangeSqInv[light_index]);

		// Tangent space, like SunLightDir above, because that is the space the normal read
		// out of the map lives in. The baked channel is not transformed at all, which is why
		// a baked lamp has never agreed with the bumps it was supposed to be lighting.
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light)) * atten;
	}
	else
#endif
	{
	Out.PointLightDir.rgb = 2.0f * vPointLightDir.rgb - 1.0f;
	}
	Out.PointLightDir.a = vPointLightDir.a;
	#endif
	
	Out.VertexColor = vVertexColor;
	
	//STR: note that these are not in TBN space.. (used for fresnel only..)
	Out.ViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	//Out.ViewDir = mul(TBNMatrix, Out.ViewDir);

	Out.WorldNormal = vWorldN;
	//Out.WorldNormal = mul(TBNMatrix, Out.WorldNormal);

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}




PS_OUTPUT ps_main_bump_bark( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
/*-	//Parallax mapping:
	//float viewVec_len = length(In.ViewDir);
	//float3 viewVec = In.ViewDir / viewVec_len;
	float3 viewVec = normalize(In.ViewDir);
	{
		float2 plxCoeffs = float2(0.04, -0.02) * debug_vector.w;
		float height = tex2D(NormalTextureSampler, In.Tex0).a;
		float offset = height * plxCoeffs.x + plxCoeffs.y;
		In.Tex0 = In.Tex0 + offset * viewVec.xy;
	}
*/
	
	float3 normal = 0.25*(2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);

	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount * sun_amount))) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	
	
	float fresnel = 1-(saturate(dot( In.ViewDir, In.WorldNormal)));
	//-float fresnel = 1-(saturate(dot( viewVec, In.WorldNormal)));

	// Output.RGBColor.rgb *= fresnel; 
	Output.RGBColor.rgb *= max(0.6,fresnel*fresnel+0.1); 
	
	Output.RGBColor.rgb = OUTPUT_GAMMA(Output.RGBColor.rgb);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}




VertexShader vs_main_bump_compiled_PCF_NONE = compile VS_PROFILE vs_main_bump(PCF_NONE);
VertexShader vs_main_bump_compiled_PCF_DEFAULT = compile VS_PROFILE vs_main_bump(PCF_DEFAULT);
VertexShader vs_main_bump_compiled_PCF_NVIDIA = compile VS_PROFILE_EXT vs_main_bump(PCF_NVIDIA);

VertexShader vs_main_bump_bark_compiled_PCF_NONE = compile VS_PROFILE vs_main_bump_bark(PCF_NONE);
VertexShader vs_main_bump_bark_compiled_PCF_DEFAULT = compile VS_PROFILE vs_main_bump_bark(PCF_DEFAULT);
VertexShader vs_main_bump_bark_compiled_PCF_NVIDIA = compile VS_PROFILE_EXT vs_main_bump_bark(PCF_NVIDIA);


technique bumpmap
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE ps_main_bump(PCF_NONE);
	}
}
technique bumpmap_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE ps_main_bump(PCF_DEFAULT);
	}
}
technique bumpmap_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump(PCF_NVIDIA);
	}
}

DEFINE_LIGHTING_TECHNIQUE(bumpmap, 1, 1, 0, 0, 0)

//-----
technique dot3
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE ps_main_bump_simple(PCF_NONE);
	}
}
technique dot3_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE ps_main_bump_simple(PCF_DEFAULT);
	}
}
technique dot3_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3, 0, 1, 0, 0, 0)
//-----
technique dot3_multitex
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE ps_main_bump_simple_multitex(PCF_NONE);
	}
}
technique dot3_multitex_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE ps_main_bump_simple_multitex(PCF_DEFAULT);
	}
}
technique dot3_multitex_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple_multitex(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_multitex, 0, 1, 0, 0, 0)


//-----
technique dot3_season
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE ps_main_bump_season(PCF_NONE);
	}
}
technique dot3_season_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE ps_main_bump_season(PCF_DEFAULT);
	}
}
technique dot3_season_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_season(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_season, 0, 1, 0, 0, 0)
//-----








///
/////////////TREE BARK SHADER
//-----
technique dot3_bark
{
	pass P0
	{
		VertexShader = vs_main_bump_bark_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE ps_main_bump_bark(PCF_NONE);
	}
}
technique dot3_bark_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_bark_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE ps_main_bump_bark(PCF_DEFAULT);
	}
}
technique dot3_bark_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_bark_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_bark(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_bark, 0, 1, 0, 0, 0)
//-----











//-----
struct VS_OUTPUT_PARALLAX
{
	float4 Pos					: POSITION;
	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float3 SunLightDir			: TEXCOORD1;//sun light dir in pixel coordinates
	float3 SkyLightDir			: TEXCOORD2;//light diffuse for bump
	float4 PointLightDir		: TEXCOORD3;//light ambient for bump
	float4 ShadowTexCoord		: TEXCOORD4;
	float2 ShadowTexelPos		: TEXCOORD5;
	
	float3 ViewDir				: TEXCOORD6;
	float4 WorldNormal			: TEXCOORD7;
	float  Fog					: FOG;
};
VS_OUTPUT_PARALLAX vs_main_parallax (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0, float4 vPointLightDir : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_PARALLAX, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;


	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	if (PcfMode != PCF_NONE)
	{	
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.SunLightDir = mul(TBNMatrix, -vSunDir);
	Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
#if defined (SHADER_MODEL_3)
	if (bStaticMeshPointLights && iLightPointCount > 0)
	{
		const int light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[light_index] - vWorldPos.xyz;
		float LD = dot(point_to_light, point_to_light);
		float atten = saturate(1.0f / LD) * point_light_window(LD, vLightRangeSqInv[light_index]);

		// Tangent space, like SunLightDir above, because that is the space the normal read
		// out of the map lives in. The baked channel is not transformed at all, which is why
		// a baked lamp has never agreed with the bumps it was supposed to be lighting.
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light)) * atten;
	}
	else
#endif
	{
	Out.PointLightDir.rgb = 2.0f * vPointLightDir.rgb - 1.0f;
	}
	Out.PointLightDir.a = vPointLightDir.a;
	#endif
	
	Out.VertexColor = vVertexColor;
	
	//insert from parallax shader
	//float3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
    // yay for TBN space
   // vViewDir = (mul(TBNMatrix, vViewDir));
   // Out.ViewDir = vViewDir;
	
	float3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 

    vViewDir = normalize(mul(TBNMatrix, vViewDir));
    // only return viewdir for parallax.
    Out.ViewDir = vViewDir;

	Out.WorldNormal.xyz = vWorldN;
	Out.WorldNormal.w = 1-(saturate(dot(vViewDir, vWorldN))); //.z is fresnel

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}








PS_OUTPUT ps_main_parallax( VS_OUTPUT_PARALLAX In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;

	
	//float HeightMapScale = 0.01;
		
	//float2 ParallaxOffsetTangentSpace = In.ViewTangentSpace.xy / In.ViewTangentSpace.z;	
	//ParallaxOffsetTangentSpace *= HeightMapScale;
	
	
	
//PARALLAX SECTION
	
	float2 viewpara = In.ViewDir.xy;
  {
    float factor = (0.01f * 6.3);//vSpecularColor.x);
    float BIAS = (factor * -0.5f);//-0.02; 
    float SCALE = factor;//0.04;
    
    // Parallax with offset limiting, Using the normal blue channel to take slope information into account.
    float4 Normal = tex2D(SpecularTextureSampler, In.Tex0);
    float h = Normal.a * SCALE + BIAS;
    In.Tex0.xy += h * Normal.z * viewpara; 
  }
  
//PARALLAX END


	
	
	
	
	

//NORMALMAPPING
	float3 normal;
	//normalmap type
	float rgb_or_green = tex2D(NormalTextureSampler, float2(0.5,0.5)).r;
		if (rgb_or_green > 0.005)
			{
				normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);
			}
		else
			{
				normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0h);
				normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
			}


//LIGHTING////			
	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount * sun_amount))) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	//fresnel
	
	float3 vView = normalize(In.ViewDir);
	float3 fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel* fresnel * fresnel);
	total_light.rgb += 0.5*(total_light*fresnel); 
	total_light = saturate(total_light);
	
///////////	
	
	
	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	
/////
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
	tex_col.rgb *= float3(0.9,1.1,0.9);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col.rgb *= float3(1.0,1.0,1.0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col.rgb *= float3(1.1,0.9,0.9);
	}
	else if ((season > 2.5)) //3= winter
	{
	float greyscale = dot(tex_col.rgb, float3(0.3, 0.59, 0.11));
	tex_col.rgb = lerp(greyscale,tex_col.rgb,0.75);
	float h = pow(tex2D(SpecularTextureSampler, In.Tex0).a,2);
	h = saturate(h + 0.5);
	  h = 1;
	float3 snow = tex2D(EnvTextureSampler, In.Tex0).rgb;
	tex_col.rgb = lerp(tex_col.rgb,snow,h);
	}
////

	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	
	if ((season < 2.5)) //  not winter (3= winter)
	{
	//parallax height darkening
	float light_intenisty = dot(total_light.rgb, float3(0.3, 0.59, 0.11));
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,	(Output.RGBColor.rgb * (0.35+fresnel)),light_intenisty);
	
	
	float h = tex2D(SpecularTextureSampler, In.Tex0).a;
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb*0.75,Output.RGBColor.rgb*1.2,h);
	}
	else
	{
	float light_intenisty = dot(total_light.rgb, float3(0.3, 0.59, 0.11));
	float3 outcolour = lerp(Output.RGBColor.rgb,	(Output.RGBColor.rgb * (0.35+fresnel)),light_intenisty);
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,	outcolour,0.5);
	
	float h = tex2D(SpecularTextureSampler, In.Tex0).a;
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*1.2,h);
	}

	//
	
	
	
	Output.RGBColor.rgb = OUTPUT_GAMMA(Output.RGBColor.rgb);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_main_parallax_multitex( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;//In.LightAmbient;
	
	
	
	
//PARALLAX SECTION
	
	float2 viewpara = In.ViewDir.xy;
  {
    float factor = (0.01f * 6.3);//vSpecularColor.x);
    float BIAS = (factor * -0.5f);//-0.02; 
    float SCALE = factor;//0.04;
    
    // Parallax with offset limiting, Using the normal blue channel to take slope information into account.
    float4 Normal = tex2D(SpecularTextureSampler, In.Tex0);
    float h = Normal.a * SCALE + BIAS;
    In.Tex0.xy += h * Normal.z * viewpara; 
  }
  
//PARALLAX END
	
	

//NORMALMAPPING
	float3 normal;
	//normalmap type
	float rgb_or_green = tex2D(NormalTextureSampler, float2(0.5,0.5)).r;
		if (rgb_or_green > 0.005)
			{
				normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);
			}
		else
			{
				normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0h);
				normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
			}


//LIGHTING////			
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	float4 tex_col2 = tex2D(Diffuse2Sampler, In.Tex0 * uv_2_scale);
	
	float4 multi_tex_col = tex_col;
	float inv_alpha = (1.0f - In.VertexColor.a);
	multi_tex_col.rgb *= inv_alpha;
	multi_tex_col.rgb += tex_col2.rgb * In.VertexColor.a;
	
	//!!
	INPUT_TEX_GAMMA(multi_tex_col.rgb);
/////
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
	multi_tex_col.rgb *= float3(0.9,1.1,0.9);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	multi_tex_col.rgb *= float3(1.0,1.0,1.0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	multi_tex_col.rgb *= float3(1.1,0.9,0.9);
	}
	else if ((season > 2.5)) //3= winter
	{
	float greyscale = dot(multi_tex_col.rgb, float3(0.3, 0.59, 0.11));
	multi_tex_col.rgb = lerp(greyscale,multi_tex_col.rgb,0.75);
	float h = tex2D(SpecularTextureSampler, In.Tex0*0.5).a;
	 h *= tex2D(SpecularTextureSampler, In.Tex0).a;
	 h += 0.5;
	  h = 1;
	float3 snow = tex2D(EnvTextureSampler, In.Tex0).rgb;
	multi_tex_col.rgb = lerp(multi_tex_col.rgb,snow,saturate(h));
	}
////
	
	
	

	float sun_amount = 1.0f;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
	total_light += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount)) * vSunColor;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
	#endif

	//fresnel
	float3 vView = normalize(In.ViewDir);
	float3 fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel* fresnel * fresnel);
	total_light.rgb += 0.5*(total_light*fresnel); 
	total_light = saturate(total_light);
///////////	
	
	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0f;
	
	Output.RGBColor *= multi_tex_col;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	Output.RGBColor.a *= In.PointLightDir.a;
	
	if ((season < 2.5)) //  not winter (3= winter)
	{
	//parallax height darkening
	float light_intenisty = dot(total_light.rgb, float3(0.3, 0.59, 0.11));
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,	(Output.RGBColor.rgb * (0.35+fresnel)),light_intenisty);
	
	
	float h = tex2D(SpecularTextureSampler, In.Tex0).a;
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb*0.75,Output.RGBColor.rgb*1.2,h);
	//
	}
else
	{
	float light_intenisty = dot(total_light.rgb, float3(0.3, 0.59, 0.11));
	float3 outcolour = lerp(Output.RGBColor.rgb,	(Output.RGBColor.rgb * (0.35+fresnel)),light_intenisty);
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,	outcolour,0.5);
	
	float h = tex2D(SpecularTextureSampler, In.Tex0).a;
	Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*1.2,h);

	}

	
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



VertexShader vs_main_parallax_compiled_PCF_NONE = compile VS_PROFILE vs_main_parallax(PCF_NONE);
VertexShader vs_main_parallax_compiled_PCF_DEFAULT = compile VS_PROFILE vs_main_parallax(PCF_DEFAULT);
VertexShader vs_main_parallax_compiled_PCF_NVIDIA = compile VS_PROFILE vs_main_parallax(PCF_NVIDIA);


//-----
technique parallax_ground
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax(PCF_NONE);
	}
}
technique parallax_ground_SHDW
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax(PCF_DEFAULT);
	}
}
technique parallax_ground_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(parallax_ground, 0, 1, 0, 0, 0)
//-----
technique parallax_ground_multitex
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax_multitex(PCF_NONE);
	}
}
technique parallax_ground_multitex_SHDW
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax_multitex(PCF_DEFAULT);
	}
}
technique parallax_ground_multitex_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_parallax_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_HIGH ps_main_parallax_multitex(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(parallax_ground_multitex, 0, 1, 0, 0, 0)



















//---
struct VS_OUTPUT_ENVMAP_SPECULAR
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float4 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
#if defined (SHADER_MODEL_3)
	// zw carry the bind pose position's x and y for the blood decals, and
	// vSpecular.w its z. This structure stands at nine of the ten pixel inputs,
	// so what it had to give was components, and these were the three spare.
	// A read of this member is the miss the compiler does not catch - a float4
	// passed where a float2 is wanted truncates in silence - so every read of
	// it in this family spells .xy, and a new one must too.
	float4 ShadowTexelPos		: TEXCOORD3;
#else
	float2 ShadowTexelPos		: TEXCOORD3;
#endif
#if defined (SHADER_MODEL_3)
	float4 vSpecular            : TEXCOORD4;	// w: the bind pose position, z
#else
	float3 vSpecular            : TEXCOORD4;
#endif
#if defined (SHADER_MODEL_3)
	// Which way this surface reflects, in world space. The sphere map coordinate beside it is built
	// in VIEW space, which is why the stock reflection never moves when a blade is turned: it does
	// not know where anything is. This does, and it is worked out in the vertex shader because the
	// direction varies smoothly and the camera is a uniform. The cosine between the normal and the
	// view rides in w for the Fresnel a later layer will want; it costs nothing.
	float4 WorldReflect			: TEXCOORD5;
#endif
#if defined (SHADER_MODEL_3)
	// What the lamps put on this blade, summed at the vertex. Not added into vSpecular
	// and not multiplied by the vertex colour: it is light arriving rather than a
	// property of the surface, and the sun's shadow term must not reach it.
	float3 LampSpecular		: TEXCOORD6;
#endif
};
VS_OUTPUT_ENVMAP_SPECULAR vs_envmap_specular(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_ENVMAP_SPECULAR, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	
	if(bUseMotionBlur)	//motion blur flag!?!
	{
		float4 vWorldPos1 = mul(matMotionBlur, vPosition);
		float3 delta_vector = vWorldPos1 - vWorldPos;
		float maxMoveLength = length(delta_vector);
		float3 moveDirection = delta_vector / maxMoveLength; //normalize(delta_vector);
		
		if(maxMoveLength > 0.25f)
		{
			maxMoveLength = 0.25f;
			vWorldPos1.xyz = vWorldPos.xyz + delta_vector * maxMoveLength;
		}
		
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.12f) ? 1 : 0;

		float y_factor = saturate(vPosition.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float extra_alpha = 0.1f;
		float start_alpha = (1.0f+extra_alpha);
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vColor.a = saturate(0.5f - vPosition.y) + alpha + 0.25;
		
		Out.Pos = mul(matViewProj, vWorldPos);
	}
	else 
	{
		Out.Pos = mul(matWorldViewProj, vPosition);
	}

	Out.Tex0.xy = tc;

	float3 relative_cam_pos = normalize(vCameraPos - vWorldPos);
	float2 envpos;
	float3 tempvec = relative_cam_pos - vWorldN;
	float3 vHalf = normalize(relative_cam_pos - vSunDir);
	float3 fSpecular = spec_coef * vSunColor * vSpecularColor * pow( saturate( dot( vHalf, vWorldN) ), fMaterialPower);
	Out.vSpecular.rgb = fSpecular;
	Out.vSpecular.rgb *= vColor.rgb;

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	#if defined (SHADER_MODEL_3)
	// The same function two other families already call from their vertex shaders,
	// and exclude_0 is false here because this family has no per pixel path for the
	// strongest lamp to double.
	Out.LampSpecular = calculate_point_lights_specular(vWorldPos.xyz, vWorldN, relative_cam_pos, false).rgb
		* fWeaponLampSpecular;
#endif

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	//shadow mapping variables
	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLight.a = vColor.a;

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos.xy = (Out.ShadowTexCoord * fShadowMapSize).xy;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
#if defined (SHADER_MODEL_3)
	// The bind pose for the blood decals, in the three components this structure had spare.
	Out.ShadowTexelPos.zw = vPosition.xy;
	Out.vSpecular.w = vPosition.z;
#endif

}


VS_OUTPUT_ENVMAP_SPECULAR vs_envmap_specular_Instanced(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, 
														float2 tc : TEXCOORD0, float4 vColor : COLOR0,
														 //instance data:
													   float3   vInstanceData0 : TEXCOORD1, float3   vInstanceData1 : TEXCOORD2,
													   float3   vInstanceData2 : TEXCOORD3, float3   vInstanceData3 : TEXCOORD4)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_ENVMAP_SPECULAR, Out);

	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);

	float4 vWorldPos = mul(matWorldOfInstance, vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorldOfInstance, vNormal));	
	
	
	if(bUseMotionBlur)	//motion blur flag!?!
	{
		float4 vWorldPos1;
		float3 moveDirection;
		if(true)	//instanced meshes dont have valid matMotionBlur!
		{
			const float blur_len = 0.2f;
			moveDirection = -normalize( float3(matWorldOfInstance[0][0],matWorldOfInstance[1][0],matWorldOfInstance[2][0]) );	//using x axis !
			moveDirection.y -= blur_len * 0.285;	//low down blur for big blur_lens (show more like a spline)
			vWorldPos1 = vWorldPos + float4(moveDirection,0) * blur_len;
		}
		else
		{
			vWorldPos1 = mul(matMotionBlur, vPosition);
			moveDirection = normalize(vWorldPos1 - vWorldPos);
		}
		
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.12f) ? 1 : 0;

		float y_factor = saturate(vPosition.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float extra_alpha = 0.1f;
		float start_alpha = (1.0f+extra_alpha);
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vColor.a = saturate(0.5f - vPosition.y) + alpha + 0.25;
	}
	
	Out.Pos = mul(matViewProj, vWorldPos);

	Out.Tex0.xy = tc;

	float3 relative_cam_pos = normalize(vCameraPos - vWorldPos);
	float2 envpos;
	float3 tempvec = relative_cam_pos - vWorldN;
	float3 vHalf = normalize(relative_cam_pos - vSunDir);
	float3 fSpecular = spec_coef * vSunColor * vSpecularColor * pow( saturate( dot( vHalf, vWorldN) ), fMaterialPower);
	Out.vSpecular.rgb = fSpecular;
	Out.vSpecular.rgb *= vColor.rgb;

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	#if defined (SHADER_MODEL_3)
	// The same function two other families already call from their vertex shaders,
	// and exclude_0 is false here because this family has no per pixel path for the
	// strongest lamp to double.
	Out.LampSpecular = calculate_point_lights_specular(vWorldPos.xyz, vWorldN, relative_cam_pos, false).rgb
		* fWeaponLampSpecular;
#endif

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	//shadow mapping variables
	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLight.a = vColor.a;

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos.xy = (Out.ShadowTexCoord * fShadowMapSize).xy;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matView, vWorldPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
#if defined (SHADER_MODEL_3)
	// The bind pose for the blood decals, in the three components this structure had spare.
	Out.ShadowTexelPos.zw = vPosition.xy;
	Out.vSpecular.w = vPosition.z;
#endif

}

#if defined (SHADER_MODEL_3)
	#define ENVMAP_TAKE_THE_REFLECTED_SHARE(colour) colour *= 1.0f - mirrorFresnel * mirrorAmount
#else
	#define ENVMAP_TAKE_THE_REFLECTED_SHARE(colour)
#endif

#if defined (SHADER_MODEL_3)
	#define ENVMAP_REFLECTION(litByTheBlade) 		(lerp((litByTheBlade).rgb * In.Color.rgb * specTexture, mirrorTerm, mirrorAmount) * envColor.rgb)
#else
	#define ENVMAP_REFLECTION(litByTheBlade) 		((litByTheBlade) * (In.Color.rgb * envColor.rgb * specTexture))
#endif

PS_OUTPUT ps_envmap_specular(VS_OUTPUT_ENVMAP_SPECULAR In, uniform const int PcfMode)
{
#if defined (SHADER_MODEL_3)
	float3 mirrorTerm = 0.0f;
	float3 mirrorFresnel = 0.0f;
	float mirrorAmount = 0.0f;
	float3 pictureLevel = 0.0f;
#endif

	PS_OUTPUT Output;
	
	// Compute half vector for specular lighting
	//   float3 vHalf = normalize(normalize(-ViewPos) + normalize(g_vLight - ViewPos));
	float4 texColor = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(texColor.rgb);
	
	float3 specTexture = tex2D(SpecularTextureSampler, In.Tex0.xy).rgb;
	float3 fSpecular = specTexture * In.vSpecular.rgb;
	
	//	float3 relative_cam_pos = normalize(vCameraPos - In.worldPos);
	//	float3 vHalf = normalize(relative_cam_pos - vSunDir);
	/*	
	float2 envpos;
	float3 tempvec =relative_cam_pos -  In.worldNormal ;
//	envpos.x = tempvec.x;
//	envpos.y = tempvec.z;
	envpos.xy = tempvec.xz;
	envpos += 1.0f;
	envpos *= 0.5f;
*/	
	float3 envColor = tex2D(EnvTextureSampler, In.Tex0.zw).rgb;

#if defined (SHADER_MODEL_3)
	// The place this blade is actually in, instead of the village painted on the sphere map. The
	// picture's own average is its coarsest mip - level fifteen clamps to the smallest level
	// whatever size a module uses - so the substitution keeps the level the artist chose and
	// changes only what is in it. Strength zero leaves the texture texel for texel.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		pictureLevel = tex2Dlod(EnvTextureSampler, float4(In.Tex0.zw, 0.0f, 15.0f)).rgb;

		envColor = mirror_the_place(envColor, pictureLevel, In.WorldReflect.xyz);
	}

	// And then the air, at its own strength, because what is in envColor is the reflection itself
	// and not a multiplier on one: a blade under water shows the murk rather than a village cooled
	// by it. Outside the test above on purpose - the fog is worth having in the frame after a
	// device reset, where the cube is gone and its strength is zero.
	envColor = lerp(envColor, vWse2SkyFog.rgb, vWse2SkyFog.a);

	// The quantity rather than the difference, unlike the ambient's view: here the quantity IS a
	// picture, and whether it is the right picture is the whole question.
	if (bSkyAmbientCubeDebug)
	{
		Output.RGBColor = float4(envColor, 1.0f);
		return Output;
	}
#endif
	
	// Compute normal dot half for specular light
	//	float4 fSpecular = 4.0f * specColor * vSpecularColor * pow( saturate( dot( vHalf, normalize( In.worldNormal) ) ), fMaterialPower);

	
	if ((PcfMode != PCF_NONE))
	{
		
		float sun_amount = 0.1f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos.xy);
		//		sun_amount *= sun_amount;
		float4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular) * sun_amount;
#if defined (SHADER_MODEL_3)
	// Schlick with the specular map as F0 - which is what a metal's reflectance is - rising to
	// one at grazing angles as every surface does.
	//
	// In absolute radiance rather than in the picture's level: the level match in
	// mirror_the_place exists so a module's weapons carry exactly as much light as before, and
	// here the whole point is that a mirror is as bright as what it mirrors, so the match is
	// divided back out. And in the blade's own colour, which is what makes it steel rather than
	// glass: a metal has no diffuse term at all, what it shows IS its reflection tinted by its
	// own reflectance, and the painted texture is the artist's drawing of exactly that.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;

		mirrorFresnel = specTexture + (1.0f - specTexture) * pow(1.0f - saturate(In.WorldReflect.w), 5.0f);
		mirrorTerm = mirrorFresnel * (dot(cubeMean, 1.0f / 3.0f) / max(dot(pictureLevel, 1.0f / 3.0f), 0.0001f));
		mirrorAmount = saturate(fSkyReflectionMirror);
		mirrorTerm *= texColor.rgb;
	}
#endif

		#if defined (SHADER_MODEL_3)
		// Outside the sun's shadow term on purpose - a lamp is not the sun, and what it
		// lights is exactly what the sun does not reach. Gated by the same specular map as
		// the rest, so a blade drawn dull stays dull.
		vcol.rgb += specTexture * In.LampSpecular;
#endif
		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight * sun_amount + 0.3f);
	}
	else
	{
		float4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular);
		#if defined (SHADER_MODEL_3)
		// Outside the sun's shadow term on purpose - a lamp is not the sun, and what it
		// lights is exactly what the sun does not reach. Gated by the same specular map as
		// the rest, so a blade drawn dull stays dull.
		vcol.rgb += specTexture * In.LampSpecular;
#endif
		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight + 0.3f);
	}

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = 1.0f;
	
	if(bUseMotionBlur)
		Output.RGBColor.a = In.SunLight.a;
		

#if defined (SHADER_MODEL_3)
	// A blade wears what it cut. Every material drawn by this shader is a weapon - weapons2,
	// weapons3 and weapons2.lod here, vc_sword_simple and its two in Viking Conquest - so
	// there is no gate: there is nothing on it that is not one. Napoleonic Wars needs no
	// copy of this, its envmap techniques going through ps_main_standart, which already has it.
	//
	// The pose rides in ShadowTexelPos.zw and vSpecular.w, which were spare: this structure
	// stands at nine of the ten pixel inputs and had no register to give.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.ShadowTexelPos.zw, In.vSpecular.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}


PS_OUTPUT ps_envmap_specular_singlespec(VS_OUTPUT_ENVMAP_SPECULAR In, uniform const int PcfMode)	//only differs by black-white specular texture usage
{
#if defined (SHADER_MODEL_3)
	float3 mirrorTerm = 0.0f;
	float3 mirrorFresnel = 0.0f;
	float mirrorAmount = 0.0f;
	float3 pictureLevel = 0.0f;
#endif

	PS_OUTPUT Output;
	
	// Compute half vector for specular lighting
	
	float2 spectex_Col = tex2D(SpecularTextureSampler, In.Tex0.xy).ag;
	float specTexture = dot(spectex_Col, spectex_Col) * 0.5;
	float3 fSpecular = specTexture * In.vSpecular.rgb;
	
	float4 texColor = saturate( (saturate(In.Color+0.5f)*specTexture)*2.0f+0.25f);
	// INPUT_TEX_GAMMA(texColor.rgb);
	
	//	float3 relative_cam_pos = normalize(vCameraPos - In.worldPos);
	//	float3 vHalf = normalize(relative_cam_pos - vSunDir);
	/*	
	float2 envpos;
	float3 tempvec =relative_cam_pos -  In.worldNormal ;
//	envpos.x = tempvec.x;
//	envpos.y = tempvec.z;
	envpos.xy = tempvec.xz;
	envpos += 1.0f;
	envpos *= 0.5f;
*/	
	float3 envColor = tex2D(EnvTextureSampler, In.Tex0.zw).rgb;

#if defined (SHADER_MODEL_3)
	// The place this blade is actually in, instead of the village painted on the sphere map. The
	// picture's own average is its coarsest mip - level fifteen clamps to the smallest level
	// whatever size a module uses - so the substitution keeps the level the artist chose and
	// changes only what is in it. Strength zero leaves the texture texel for texel.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		pictureLevel = tex2Dlod(EnvTextureSampler, float4(In.Tex0.zw, 0.0f, 15.0f)).rgb;

		envColor = mirror_the_place(envColor, pictureLevel, In.WorldReflect.xyz);
	}

	// And then the air, at its own strength, because what is in envColor is the reflection itself
	// and not a multiplier on one: a blade under water shows the murk rather than a village cooled
	// by it. Outside the test above on purpose - the fog is worth having in the frame after a
	// device reset, where the cube is gone and its strength is zero.
	envColor = lerp(envColor, vWse2SkyFog.rgb, vWse2SkyFog.a);

	// The quantity rather than the difference, unlike the ambient's view: here the quantity IS a
	// picture, and whether it is the right picture is the whole question.
	if (bSkyAmbientCubeDebug)
	{
		Output.RGBColor = float4(envColor, 1.0f);
		return Output;
	}
#endif
	
	// Compute normal dot half for specular light
	//	float4 fSpecular = 4.0f * specColor * vSpecularColor * pow( saturate( dot( vHalf, normalize( In.worldNormal) ) ), fMaterialPower);

	
	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = 0.1f + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos.xy);
		//		sun_amount *= sun_amount;
		float4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular) * sun_amount;
#if defined (SHADER_MODEL_3)
	// Schlick with the specular map as F0 - which is what a metal's reflectance is - rising to
	// one at grazing angles as every surface does.
	//
	// In absolute radiance rather than in the picture's level: the level match in
	// mirror_the_place exists so a module's weapons carry exactly as much light as before, and
	// here the whole point is that a mirror is as bright as what it mirrors, so the match is
	// divided back out. And in the blade's own colour, which is what makes it steel rather than
	// glass: a metal has no diffuse term at all, what it shows IS its reflection tinted by its
	// own reflectance, and the painted texture is the artist's drawing of exactly that.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;

		mirrorFresnel = specTexture + (1.0f - specTexture) * pow(1.0f - saturate(In.WorldReflect.w), 5.0f);
		mirrorTerm = mirrorFresnel * (dot(cubeMean, 1.0f / 3.0f) / max(dot(pictureLevel, 1.0f / 3.0f), 0.0001f));
		mirrorAmount = saturate(fSkyReflectionMirror);
		mirrorTerm *= texColor.rgb;
	}
#endif

		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight * sun_amount + 0.3f);
	}
	else
	{
		float4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular);
		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight + 0.3f);
	}

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = 1.0f;
	/*
	if(bUseMotionBlur)
		Output.RGBColor.a = In.SunLight.a;
	*/
	
	return Output;
}

DEFINE_TECHNIQUES(envmap_specular_diffuse, vs_envmap_specular, ps_envmap_specular)
DEFINE_TECHNIQUES(envmap_specular_diffuse_Instanced, vs_envmap_specular_Instanced, ps_envmap_specular)
DEFINE_TECHNIQUES(watermap_for_objects, vs_envmap_specular, ps_envmap_specular_singlespec)

//---
struct VS_OUTPUT_BUMP_DYNAMIC
{
	float4 Pos					: POSITION;
	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
	#ifndef USE_LIGHTING_PASS
	float3 vec_to_light_0		: TEXCOORD1;
	float3 vec_to_light_1		: TEXCOORD2;
	float3 vec_to_light_2		: TEXCOORD3;
	#endif
	// The four the author wrote and could not afford: three lamps was an instruction
	// budget, not a design. Shader model 3 has the room, and these are the registers he
	// reserved for them, named as he named them. Ten of ten input registers are in use
	// after this, counting Fog, which is not a dedicated register under ps_3_0.
#if defined (SHADER_MODEL_3)
	float3 vec_to_light_3		: TEXCOORD4;
	float3 vec_to_light_4		: TEXCOORD5;
	float3 vec_to_light_5		: TEXCOORD6;
	float3 vec_to_light_6		: TEXCOORD7;
#endif
	float  Fog					: FOG;
};
VS_OUTPUT_BUMP_DYNAMIC vs_main_bump_interior (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP_DYNAMIC, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
   Out.Pos = mul(matWorldViewProj, vPosition);
   Out.Tex0 = tc;
   
   float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
   float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
   float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space


   float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	#ifndef USE_LIGHTING_PASS
	float3 point_to_light = vLightPosDir[iLightIndices[0]]-vWorldPos.xyz;
	Out.vec_to_light_0.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[1]]-vWorldPos.xyz;
	Out.vec_to_light_1.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[2]]-vWorldPos.xyz;
	Out.vec_to_light_2.xyz =  mul(TBNMatrix, point_to_light);
#if defined (SHADER_MODEL_3)
	point_to_light = vLightPosDir[iLightIndices[3]]-vWorldPos.xyz;
	Out.vec_to_light_3.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[4]]-vWorldPos.xyz;
	Out.vec_to_light_4.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[5]]-vWorldPos.xyz;
	Out.vec_to_light_5.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[6]]-vWorldPos.xyz;
	Out.vec_to_light_6.xyz =  mul(TBNMatrix, point_to_light);
#endif
	#endif
	
   	Out.VertexColor = vVertexColor;

   //apply fog
   float3 P = mul(matWorldView, vPosition); //position in view space
   float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
   CLAMP_COLOR_OUTPUT(Out.VertexColor);
   return Out;
}
PS_OUTPUT ps_main_bump_interior( VS_OUTPUT_BUMP_DYNAMIC In)
{ 
    PS_OUTPUT Output;
    
    float4 total_light = vAmbientColor;//In.LightAmbient;
    

	#ifndef USE_LIGHTING_PASS
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
 
//	float3 abs_min_vec_to_light = float3(100000, 100000, 100000);
    
#if defined (SHADER_MODEL_3)
	total_light.rgb += interior_lamp(0, In.vec_to_light_0.xyz, normal, false);
	total_light.rgb += interior_lamp(1, In.vec_to_light_1.xyz, normal, false);
	total_light.rgb += interior_lamp(2, In.vec_to_light_2.xyz, normal, false);
	total_light.rgb += interior_lamp(3, In.vec_to_light_3.xyz, normal, false);
	total_light.rgb += interior_lamp(4, In.vec_to_light_4.xyz, normal, false);
	total_light.rgb += interior_lamp(5, In.vec_to_light_5.xyz, normal, false);
	total_light.rgb += interior_lamp(6, In.vec_to_light_6.xyz, normal, false);
#else
//	float LD = In.vec_to_light_0.w;
	float LD = dot(In.vec_to_light_0.xyz,In.vec_to_light_0.xyz);
	float3 L = normalize(In.vec_to_light_0.xyz);
	float wNdotL = dot(normal, L);
	total_light += saturate(wNdotL) * vLightDiffuse[iLightIndices[0]] /(LD);
	
//	LD = In.vec_to_light_1.w;
	LD = dot(In.vec_to_light_1.xyz,In.vec_to_light_1.xyz);
	L = normalize(In.vec_to_light_1.xyz);
	wNdotL = dot(normal, L);
	total_light += saturate(wNdotL) * vLightDiffuse[iLightIndices[1]] /(LD);

//	LD = In.vec_to_light_2.w;
	LD = dot(In.vec_to_light_2.xyz,In.vec_to_light_2.xyz);
	L = normalize(In.vec_to_light_2.xyz);
	wNdotL = dot(normal, L);
	total_light += saturate(wNdotL) * vLightDiffuse[iLightIndices[2]] /(LD);
#endif
	#endif

//	Output.RGBColor = saturate(total_light * 0.6f) * 1.66f;
	Output.RGBColor = float4(total_light.rgb, 1.0);
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
    INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
//	Output.RGBColor = saturate(Output.RGBColor);
    Output.RGBColor.rgb = saturate(OUTPUT_GAMMA(Output.RGBColor.rgb));
    Output.RGBColor.a = In.VertexColor.a;

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique bumpmap_interior
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump_interior();
		PixelShader = compile PS_PROFILE ps_main_bump_interior();
	}
}

struct VS_OUTPUT_BUMP_DYNAMIC_NEW
{
	float4 Pos					: POSITION;
	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
	#ifndef USE_LIGHTING_PASS
	float3 vec_to_light_0		: TEXCOORD1;
	float3 vec_to_light_1		: TEXCOORD2;
	float3 vec_to_light_2		: TEXCOORD3;
	#endif
	float3 ViewDir				: TEXCOORD4;
	// Three more and not four: ViewDir has TEXCOORD4 in this variant. Ten of ten input
	// registers are in use after this, counting Fog.
#if defined (SHADER_MODEL_3)
	float3 vec_to_light_3		: TEXCOORD5;
	float3 vec_to_light_4		: TEXCOORD6;
	float3 vec_to_light_5		: TEXCOORD7;
#endif
	
	float  Fog					: FOG;
};


VS_OUTPUT_BUMP_DYNAMIC_NEW vs_main_bump_interior_new (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP_DYNAMIC_NEW, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;

	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space


	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	#ifndef USE_LIGHTING_PASS
	float3 point_to_light = vLightPosDir[iLightIndices[0]]-vWorldPos.xyz;
	Out.vec_to_light_0.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[1]]-vWorldPos.xyz;
	Out.vec_to_light_1.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[2]]-vWorldPos.xyz;
	Out.vec_to_light_2.xyz =  mul(TBNMatrix, point_to_light);
#if defined (SHADER_MODEL_3)
	point_to_light = vLightPosDir[iLightIndices[3]]-vWorldPos.xyz;
	Out.vec_to_light_3.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[4]]-vWorldPos.xyz;
	Out.vec_to_light_4.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[5]]-vWorldPos.xyz;
	Out.vec_to_light_5.xyz =  mul(TBNMatrix, point_to_light);
#endif
	#endif
	
	Out.VertexColor = vVertexColor;
	
	float3 viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
	Out.ViewDir =  mul(TBNMatrix, viewdir);

	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}

//uses standart-style normal maps
PS_OUTPUT ps_main_bump_interior_new( VS_OUTPUT_BUMP_DYNAMIC_NEW In, uniform const bool use_specularmap ) //ps_main_bump_interior with std normalmaps
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;

	// effective lights!?

	#ifndef USE_LIGHTING_PASS
	float3 normal = 2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f;
	
	
	#if defined (SHADER_MODEL_3)
	float3 L_0 = normalize(In.vec_to_light_0.xyz);
	float LD_sq_0 = dot(In.vec_to_light_0.xyz, In.vec_to_light_0.xyz);
	float LD_0 = saturate(1.0f / LD_sq_0) * point_light_window(LD_sq_0, vLightRangeSqInv[iLightIndices[0]]);
	// Slot 0 keeps its own copy rather than going through interior_lamp, because the
	// specular below reads L_0 and LD_0, and carrying the window inside LD_0 gives the
	// highlight the same falloff as the diffuse. It is also the one slot that needs no
	// count test: nothing reaches this shader with no lamp in range at all.
	total_light.rgb += saturate(dot(normal, L_0)) * vLightDiffuse[iLightIndices[0]].rgb * LD_0;
	total_light.rgb += interior_lamp(1, In.vec_to_light_1.xyz, normal, true);
	total_light.rgb += interior_lamp(2, In.vec_to_light_2.xyz, normal, true);
	total_light.rgb += interior_lamp(3, In.vec_to_light_3.xyz, normal, true);
	total_light.rgb += interior_lamp(4, In.vec_to_light_4.xyz, normal, true);
	total_light.rgb += interior_lamp(5, In.vec_to_light_5.xyz, normal, true);
#else
//	float LD = In.vec_to_light_0.w;
	float LD_0 = saturate(1.0f / dot(In.vec_to_light_0.xyz,In.vec_to_light_0.xyz));
	float3 L_0 = normalize(In.vec_to_light_0.xyz);
	float wNdotL_0 = dot(normal, L_0);
	total_light += saturate(wNdotL_0) * vLightDiffuse[ iLightIndices[0] ] * (LD_0);

	//	LD = In.vec_to_light_1.w;
	float LD_1 = saturate(1.0f / dot(In.vec_to_light_1.xyz,In.vec_to_light_1.xyz));
	float3 L_1 = normalize(In.vec_to_light_1.xyz);
	float wNdotL_1 = dot(normal, L_1);
	total_light += saturate(wNdotL_1) * vLightDiffuse[ iLightIndices[1] ] * (LD_1);

	//	LD = In.vec_to_light_2.w;
	float LD_2 = saturate(1.0f / dot(In.vec_to_light_2.xyz,In.vec_to_light_2.xyz));
	float3 L_2 = normalize(In.vec_to_light_2.xyz);
	float wNdotL_2 = dot(normal, L_2);
	total_light += saturate(wNdotL_2) * vLightDiffuse[ iLightIndices[2] ] * (LD_2);
#endif
	#endif
	
	//	Output.RGBColor = saturate(total_light * 0.6f) * 1.66f;
	Output.RGBColor = float4(total_light.rgb, 1.0);
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	if(use_specularmap)
	{
		float4 fSpecular = 0;
		
		//light0 specular
		float4 light0_specColor = vLightDiffuse[ iLightIndices[0] ] * LD_0;
		float3 vHalf_0 = normalize( In.ViewDir + L_0 );
		fSpecular = light0_specColor * pow( saturate(dot(vHalf_0, normal)), fMaterialPower);
		
		/* makes 65 instruction:
		//light1 specular
		float4 light1_specColor = vLightDiffuse[ iLightIndices[1] ] * LD_1;
		float3 vHalf_1 = normalize( In.ViewDir + L_1 );
		fSpecular += light1_specColor * pow( saturate(dot(vHalf_1, normal)), fMaterialPower);
		*/
		//light2 specular
		//float4 light2_specColor = vLightDiffuse[2] * LD_2;
		//float3 vHalf_2 = normalize( In.ViewDir + L_2 );
		//fSpecular += light2_specColor * pow( saturate(dot(vHalf_2, normal)), fMaterialPower);
		
		float4 specColor = 0.1 * spec_coef * vSpecularColor;
		float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0).rgb,0.33);	//get more precision from specularmap
		specColor *= spec_tex_factor;
		
		Output.RGBColor += specColor * fSpecular;
	}
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor = saturate(Output.RGBColor);
	Output.RGBColor.a = In.VertexColor.a;
	
	return Output;
}

technique bumpmap_interior_new
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump_interior_new();
		PixelShader = compile PS_PROFILE ps_main_bump_interior_new(false);
	}
}

technique bumpmap_interior_new_specmap
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump_interior_new();
		PixelShader = compile PS_PROFILE ps_main_bump_interior_new(true);
	}
}

DEFINE_LIGHTING_TECHNIQUE(bumpmap_interior, 1, 1, 0, 0, 0)
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef STANDART_SHADERS


struct VS_OUTPUT_STANDART 
{
	float4 Pos					: POSITION;
	float  Fog					: FOG;
	
	float4 VertexColor			: COLOR0;
	#ifdef INCLUDE_VERTEX_LIGHTING 
	float3 VertexLighting		: COLOR1;
	#endif
	
#if defined (SHADER_MODEL_3)
	// zw carry the bind pose position's x and y for the blood decals, and
	// WorldPos.w its z. This structure has no free register - that is what the
	// compiler said when the sky cube needed one - so what is left is
	// components, and these were the last three.
	//
	// This is the one packing here whose misses the compiler cannot catch: a
	// tex2D of a float4 truncates to xy in silence. So every read of Tex0 in
	// this family spells out .xy, and a new one must too.
	float4 Tex0					: TEXCOORD0;
#else
	float2 Tex0					: TEXCOORD0;
#endif
	// The fourth component of each of the three below carries the world normal, which
	// the sky cube's ambient needs per pixel and which has nowhere else to ride: all ten
	// input registers are spent, so what is left is components. Written in the same
	// if (use_bumpmap) branch that writes the vectors and read only there - without a
	// normal map SunLightDir.xyz IS the world normal already.
#if defined (SHADER_MODEL_3)
	float4 SunLightDir			: TEXCOORD1;
	float4 SkyLightDir			: TEXCOORD2;
#else
	float3 SunLightDir			: TEXCOORD1;
	float3 SkyLightDir			: TEXCOORD2;
#endif
	#ifndef USE_LIGHTING_PASS 
	float4 PointLightDir		: TEXCOORD3;
	#endif
	float4 ShadowTexCoord		: TEXCOORD4;
#if !defined (SHADER_MODEL_3)
	// Reclaimed under shader model 3, where the sky highlight needs the register more than
	// this needs a slot of its own: every write of it was ShadowTexCoord times a uniform,
	// and a uniform scale commutes with interpolation, so the pixel shader arrives at the
	// same number. See STANDART_SHADOW_TEXEL_POS.
	float2 ShadowTexelPos		: TEXCOORD5;
#endif
#if defined (SHADER_MODEL_3)
	float4 ViewDir				: TEXCOORD6;
#else
	float3 ViewDir				: TEXCOORD6;
#endif
#if defined (SHADER_MODEL_3)
	// Where this pixel is, which the sky highlight needs and nothing here carried:
	// the direction a surface mirrors is the camera and the point, and the point was
	// missing. Written at the end of each vertex shader because two of the three move
	// the position afterwards for the flag wave.
	float4 WorldPos				: TEXCOORD5;	// w: the bind pose position, z
#endif
};

VS_OUTPUT_STANDART vs_main_standart (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, 
										float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, 
										float4 vVertexColor : COLOR0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_STANDART, Out);

#if defined (SHADER_MODEL_3)
	// The bind pose position for the blood decals, taken HERE and not where it is
	// written: this family moves vPosition itself further down - the flag wave, the
	// sail - and a stain has to stay on the cloth rather than travel with the gust.
	// vPosition is that position already, so nothing is computed for it.
	float3 bindPos = vPosition.xyz;
	Out.Tex0.zw = bindPos.xy;
	Out.WorldPos.w = bindPos.z;
#endif
	
	float4 vObjectPos;
	float3 vObjectN, vObjectT, vObjectB;
	
	if(use_skinning) {
		vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
		
		vObjectN = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vNormal) * vBlendWeights.x
									+ mul((float3x3)matWorldArray[vBlendIndices.y], vNormal) * vBlendWeights.y
									+ mul((float3x3)matWorldArray[vBlendIndices.z], vNormal) * vBlendWeights.z
									+ mul((float3x3)matWorldArray[vBlendIndices.w], vNormal) * vBlendWeights.w);
									
		if(use_bumpmap)
		{
			vObjectT = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vTangent) * vBlendWeights.x
										+ mul((float3x3)matWorldArray[vBlendIndices.y], vTangent) * vBlendWeights.y
										+ mul((float3x3)matWorldArray[vBlendIndices.z], vTangent) * vBlendWeights.z
										+ mul((float3x3)matWorldArray[vBlendIndices.w], vTangent) * vBlendWeights.w);
			
			// vObjectB = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vBinormal) * vBlendWeights.x
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.y], vBinormal) * vBlendWeights.y
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.z], vBinormal) * vBlendWeights.z
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.w], vBinormal) * vBlendWeights.w);
			vObjectB = /*normalize*/( cross( vObjectN, vObjectT ));	
			bool left_handed = (dot(cross(vNormal,vTangent),vBinormal) < 0.0f);
			if(left_handed) {
				vObjectB = -vObjectB;
			}
		}
	}
	else {
		vObjectPos = vPosition;
		
		vObjectN = vNormal;
									
		if(use_bumpmap)
		{
			vObjectT = vTangent;
			vObjectB = vBinormal;
		}
	}
	
	float4 vWorldPos = mul(matWorld, vObjectPos);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN));	
	
	const bool use_motion_blur = bUseMotionBlur && (!use_skinning);
	
	if(use_motion_blur)	//motion blur flag!?!
	{
		#ifdef STATIC_MOVEDIR //(used in instanced rendering )
			const float blur_len = 0.25f;
			float3 moveDirection = -normalize( float3(matWorld[0][0],matWorld[1][0],matWorld[2][0]) );
			moveDirection.y -= blur_len * 0.285;	//low down blur for big blur_lens (show more like a spline)
			float4 vWorldPos1 = vWorldPos + float4(moveDirection,0) * blur_len;
		#else 
			float4 vWorldPos1 = mul(matMotionBlur, vObjectPos);
			float3 moveDirection = normalize(vWorldPos1 - vWorldPos);
		#endif
		
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.1f) ? 1 : 0;

		float y_factor = saturate(vObjectPos.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float extra_alpha = 0.1f;
		float start_alpha = (1.0f+extra_alpha);
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vVertexColor.a = saturate(0.5f - vObjectPos.y) + alpha + 0.25;
	}

	if(use_motion_blur)
	{
		Out.Pos = mul(matViewProj, vWorldPos);
	}
	else 
	{
		Out.Pos = mul(matWorldViewProj, vObjectPos);
	}

	Out.Tex0.xy = tc;
	
	
	if(use_bumpmap)
	{
		float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vObjectT));
		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		//Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
		// The axis retail never finished: the real line sat commented out beside this
		// one, with its author's own question mark against it. Off, and under shader
		// model 2, this is retail to the bit.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, float3(0,0,1));
#else
		Out.SkyLightDir.xyz = mul(TBNMatrix, float3(0,0,1)); //STR_TEMP!?
#endif
#if defined (SHADER_MODEL_3)
		// The world normal, split across the three spare components. In this branch and not in
		// the one below it, because there SunLightDir carries the normal whole.
		Out.SunLightDir.w = vWorldN.x;
		Out.SkyLightDir.w = vWorldN.y;
		Out.ViewDir.w = vWorldN.z;
#endif
		Out.VertexColor = vVertexColor;
		
		
		//point lights
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, true);
		#endif
		
		#ifndef USE_LIGHTING_PASS 
		const int effective_light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
		
		float LD = dot(point_to_light, point_to_light);
		Out.PointLightDir.a = saturate(1.0f/LD);	//prevent bloom for 1 meters
		#endif
		
		float3 viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz =  mul(TBNMatrix, viewdir);
		
		#ifndef USE_LIGHTING_PASS
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
		#endif
	}
	else {

		Out.VertexColor = vVertexColor;
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
		#endif
		
		Out.ViewDir.xyz =  normalize(vCameraPos.xyz - vWorldPos.xyz);
		
		Out.SunLightDir.xyz = vWorldN;
		#ifndef USE_LIGHTING_PASS
		Out.SkyLightDir.xyz = calculate_point_lights_specular(vWorldPos, vWorldN, Out.ViewDir.xyz, false);
		#endif
	}
	Out.VertexColor.a *= vMaterialColor.a;

	

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		#if !defined (SHADER_MODEL_3)
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
#endif
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vObjectPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
		
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#if defined (SHADER_MODEL_3)
	Out.WorldPos.xyz = vWorldPos.xyz;
#endif

	return Out;
}


VS_OUTPUT_STANDART vs_main_standart_Instanced (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, 
										float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, 
										float4 vVertexColor : COLOR0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES,
									   //instance data:
									   float3   vInstanceData0 : TEXCOORD1, float3   vInstanceData1 : TEXCOORD2,
									   float3   vInstanceData2 : TEXCOORD3, float3   vInstanceData3 : TEXCOORD4)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_STANDART, Out);

#if defined (SHADER_MODEL_3)
	// The bind pose position for the blood decals, taken HERE and not where it is
	// written: this family moves vPosition itself further down - the flag wave, the
	// sail - and a stain has to stay on the cloth rather than travel with the gust.
	// vPosition is that position already, so nothing is computed for it.
	float3 bindPos = vPosition.xyz;
	Out.Tex0.zw = bindPos.xy;
	Out.WorldPos.w = bindPos.z;
#endif
	
	float4 vObjectPos;
	float3 vObjectN, vObjectT, vObjectB;
	
	if(use_skinning) {
		//no skinned instancing support yet!
		GIVE_ERROR_HERE_VS;
	}
	else {
		vObjectPos = vPosition;
		
		vObjectN = vNormal;
									
		if(use_bumpmap)
		{
			vObjectT = vTangent;
			vObjectB = vBinormal;
		}
	}
	
	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);

	float4 vWorldPos = mul(matWorldOfInstance, vObjectPos);
	float3 vWorldN = normalize(mul((float3x3)matWorldOfInstance, vObjectN));	
	
	
	const bool use_motion_blur = bUseMotionBlur && (!use_skinning);
	
	if(use_motion_blur)	//motion blur flag!?!
	{
		float4 vWorldPos1;
		float3 moveDirection;
		if(true)	//instanced meshes dont have valid matMotionBlur!
		{
			const float blur_len = 0.2f;
			moveDirection = -normalize( float3(matWorldOfInstance[0][0],matWorldOfInstance[1][0],matWorldOfInstance[2][0]) );	//using x axis !
			moveDirection.y -= blur_len * 0.285;	//low down blur for big blur_lens (show more like a spline)
			vWorldPos1 = vWorldPos + float4(moveDirection,0) * blur_len;
		}
		else
		{		
			vWorldPos1 = mul(matMotionBlur, vObjectPos);
			moveDirection = normalize(vWorldPos1 - vWorldPos);
		}
		
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.1f) ? 1 : 0;

		float y_factor = saturate(vObjectPos.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float extra_alpha = 0.1f;
		float start_alpha = (1.0f+extra_alpha);
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vVertexColor.a = saturate(0.5f - vObjectPos.y) + alpha + 0.25;
	}
	
	
	//-- Out.Pos = mul(matWorldViewProj, vObjectPos);
    Out.Pos = mul(matViewProj, vWorldPos);
	
	Out.Tex0.xy = tc;
	
	
	if(use_bumpmap)
	{
		float3 vWorld_binormal = normalize(mul((float3x3)matWorldOfInstance, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorldOfInstance, vObjectT));
		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		//Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
		// The axis retail never finished: the real line sat commented out beside this
		// one, with its author's own question mark against it. Off, and under shader
		// model 2, this is retail to the bit.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, float3(0,0,1));
#else
		Out.SkyLightDir.xyz = mul(TBNMatrix, float3(0,0,1)); //STR_TEMP!?
#endif
#if defined (SHADER_MODEL_3)
		// The world normal, split across the three spare components. In this branch and not in
		// the one below it, because there SunLightDir carries the normal whole.
		Out.SunLightDir.w = vWorldN.x;
		Out.SkyLightDir.w = vWorldN.y;
		Out.ViewDir.w = vWorldN.z;
#endif
		Out.VertexColor = vVertexColor;
		
		
		//point lights
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, true);
		#endif
		
		#ifndef USE_LIGHTING_PASS 
		const int effective_light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
		
		float LD = dot(point_to_light, point_to_light);
		Out.PointLightDir.a = saturate(1.0f/LD);	//prevent bloom for 1 meters
		#endif
		
		float3 viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz =  mul(TBNMatrix, viewdir);
		
		#ifndef USE_LIGHTING_PASS
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
		#endif
	}
	else {

		Out.VertexColor = vVertexColor;
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
		#endif
		
		Out.ViewDir.xyz =  normalize(vCameraPos.xyz - vWorldPos.xyz);
		
		Out.SunLightDir.xyz = vWorldN;
		#ifndef USE_LIGHTING_PASS
		Out.SkyLightDir.xyz = calculate_point_lights_specular(vWorldPos, vWorldN, Out.ViewDir.xyz, false);
		#endif
	}

	Out.VertexColor.a *= vMaterialColor.a;
	

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		#if !defined (SHADER_MODEL_3)
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
#endif
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matView, vWorldPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#if defined (SHADER_MODEL_3)
	Out.WorldPos.xyz = vWorldPos.xyz;
#endif

	return Out;
}


//FOR SAILS - SAME AS vs_main_standart but has movement for sails
VS_OUTPUT_STANDART vs_main_standart_sails (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, 
										float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, 
										float4 vVertexColor : COLOR0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_STANDART, Out);

#if defined (SHADER_MODEL_3)
	// The bind pose position for the blood decals, taken HERE and not where it is
	// written: this family moves vPosition itself further down - the flag wave, the
	// sail - and a stain has to stay on the cloth rather than travel with the gust.
	// vPosition is that position already, so nothing is computed for it.
	float3 bindPos = vPosition.xyz;
	Out.Tex0.zw = bindPos.xy;
	Out.WorldPos.w = bindPos.z;
#endif
	
	float4 vPos_without_movement = vPosition;
	//LAGRANDMASTER SAIL MVOEMENT
	float WindFactor = GetWindAmount(1.0f);
	float WindRotation = GetWindDirection(1.0f);
	float2 UV;
	UV.x = tc.x;
	UV.y = 1-tc.y;
	
    // below line defines 9 sections/ points where the vertices should not move
	// left bottom (actually top) 		|| left middle 										|| left top 							|| middle bottom  									|| middle middle 													|| middle top 											|| and so on
	if(((UV.y < 0.05) && (UV.x < 0.05)) || ((UV.x > 0.95) && (UV.y < 0.05)) || (UV.y > 0.95))
	{
		vPosition.x = 	vPosition.x;
	}
	else //if not in the fixed sections of uv map then we can wave
	{
	float3 vecObjectPos = vNormal;
	float4 vecWorldPositiom = (float4)mul(matWorld,vPosition);
	float4 vecObjPositiom = (float4)mul(matWorld,vPosition);
	float3 vecWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vecWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vecWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vecWorld_tangent, vecWorld_binormal, vecWorldN); 
	
	
	//define north
	float3 NorthDir;
	NorthDir.x = 0.001;
	NorthDir.y = 0.99;
	NorthDir.z = 0.001;
	
	//initially set wind direction to north
	float4 WindDir = 1;
	WindDir.xyz = NorthDir;
	
	//get degrees to rotate wind direction
	float radians = WindRotation * 0.0174532925; //convert degrees to radians
	
	
	//ROTATE Wind direction from north to actual direction of wind // ROTATE VECTOR ON Z AXIS EQUATION
	WindDir.x = (cos(radians)*NorthDir.x) - (sin(radians)*NorthDir.y);
	WindDir.y = (sin(radians)*NorthDir.x) + (cos(radians)*NorthDir.y);
	
	float4 WindDirection = 1;
	WindDirection.xyz= mul(TBNMatrix, WindDir);
	

	float ObjdotWind = (dot(vecObjectPos.xy, WindDirection.xy)); // gets angle between object and wind direction
	//  1 and minus 1 - face normal is perpendicular to wind dir, 0 - face normal is parallel to wind dir
	
	float inflate = ObjdotWind;
	if (inflate < 0) //takes negatives and makes them positive so scale is from 0 (normal is parallel to wind dir) to 1 (normal is perpendicular to wind dir)
	{
	inflate = 0- inflate;
	}

	inflate *= WindFactor;
	 
	vPosition.x += ((inflate/6)) * sin(1.5* vPosition.y + (1.6 * WindFactor) * time_var);//inflate is 0 (normal is parallel to wind dir) to 1 (normal is perpendicular to wind dir)
    vPosition.x += ((inflate/4)) * sin(0.6* vPosition.y +  WindFactor * time_var); //creates wave moving along sails on y axis (side to side)
	
	inflate = 1 - inflate; //inverse so that inflate is 0 (normal is perpendicular to wind dir) to 1 (normal is parallel to wind dir)
	vPosition.x += ((inflate/4)) * sin(0.6* vPosition.z + WindFactor * time_var); //creates wave moving down sails on z axis
}

		
		
	float4 vObjectPos;
	float3 vObjectN, vObjectT, vObjectB;
	
	if(use_skinning) {
		vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
		
		vObjectN = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vNormal) * vBlendWeights.x
									+ mul((float3x3)matWorldArray[vBlendIndices.y], vNormal) * vBlendWeights.y
									+ mul((float3x3)matWorldArray[vBlendIndices.z], vNormal) * vBlendWeights.z
									+ mul((float3x3)matWorldArray[vBlendIndices.w], vNormal) * vBlendWeights.w);
									
		if(use_bumpmap)
		{
			vObjectT = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vTangent) * vBlendWeights.x
										+ mul((float3x3)matWorldArray[vBlendIndices.y], vTangent) * vBlendWeights.y
										+ mul((float3x3)matWorldArray[vBlendIndices.z], vTangent) * vBlendWeights.z
										+ mul((float3x3)matWorldArray[vBlendIndices.w], vTangent) * vBlendWeights.w);
			
			// vObjectB = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vBinormal) * vBlendWeights.x
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.y], vBinormal) * vBlendWeights.y
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.z], vBinormal) * vBlendWeights.z
			// 				+ mul((float3x3)matWorldArray[vBlendIndices.w], vBinormal) * vBlendWeights.w);
			vObjectB = /*normalize*/( cross( vObjectN, vObjectT ));	
			bool left_handed = (dot(cross(vNormal,vTangent),vBinormal) < 0.0f);
			if(left_handed) {
				vObjectB = -vObjectB;
			}
		}
	}
	else {
		vObjectPos = vPosition;
		
		vObjectN = vNormal;
									
		if(use_bumpmap)
		{
			vObjectT = vTangent;
			vObjectB = vBinormal;
		}
	}
	
	float4 vWorldPos = mul(matWorld, vObjectPos);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN));	
	
	const bool use_motion_blur = bUseMotionBlur && (!use_skinning);
	
	if(use_motion_blur)	//motion blur flag!?!
	{
		#ifdef STATIC_MOVEDIR //(used in instanced rendering )
			const float blur_len = 0.25f;
			float3 moveDirection = -normalize( float3(matWorld[0][0],matWorld[1][0],matWorld[2][0]) );
			moveDirection.y -= blur_len * 0.285;	//low down blur for big blur_lens (show more like a spline)
			float4 vWorldPos1 = vWorldPos + float4(moveDirection,0) * blur_len;
		#else 
			float4 vWorldPos1 = mul(matMotionBlur, vObjectPos);
			float3 moveDirection = normalize(vWorldPos1 - vWorldPos);
		#endif
		
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.1f) ? 1 : 0;

		float y_factor = saturate(vObjectPos.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float extra_alpha = 0.1f;
		float start_alpha = (1.0f+extra_alpha);
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vVertexColor.a = saturate(0.5f - vObjectPos.y) + alpha + 0.25;
	}

	if(use_motion_blur)
	{
		Out.Pos = mul(matViewProj, vWorldPos);
	}
	else 
	{
		Out.Pos = mul(matWorldViewProj, vObjectPos);
	}

	Out.Tex0.xy = tc;
	
	
	if(use_bumpmap)
	{
		float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vObjectT));
		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		//Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
		// The axis retail never finished: the real line sat commented out beside this
		// one, with its author's own question mark against it. Off, and under shader
		// model 2, this is retail to the bit.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, float3(0,0,1));
#else
		Out.SkyLightDir.xyz = mul(TBNMatrix, float3(0,0,1)); //STR_TEMP!?
#endif
#if defined (SHADER_MODEL_3)
		// The world normal, split across the three spare components.
		Out.SunLightDir.w = vWorldN.x;
		Out.SkyLightDir.w = vWorldN.y;
		Out.ViewDir.w = vWorldN.z;
#endif
		Out.VertexColor = vVertexColor;
		
		
		//point lights
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, true);
		#endif
		
		#ifndef USE_LIGHTING_PASS 
		const int effective_light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
		
		float LD = dot(point_to_light, point_to_light);
		Out.PointLightDir.a = saturate(1.0f/LD);	//prevent bloom for 1 meters
		#endif
		
		float3 viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz =  mul(TBNMatrix, viewdir);
		
		#ifndef USE_LIGHTING_PASS
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
		#endif
	}
	else {

		Out.VertexColor = vVertexColor;
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
		#endif
		
		Out.ViewDir.xyz =  normalize(vCameraPos.xyz - vWorldPos.xyz);
		
		Out.SunLightDir.xyz = vWorldN;
		#ifndef USE_LIGHTING_PASS
		Out.SkyLightDir.xyz = calculate_point_lights_specular(vWorldPos, vWorldN, Out.ViewDir.xyz, false);
		#endif
	}
	
	Out.VertexColor.a *= vMaterialColor.a;

	
	

	if (PcfMode != PCF_NONE)
	{
		float4 vWorldPos2 = mul(matWorld, vPos_without_movement);
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		#if !defined (SHADER_MODEL_3)
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
#endif
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vObjectPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
		
	// Both of them, and this shader had neither: see CLAMP_COLOR_OUTPUT for why a
	// shader model 3 build needs them at all. Nothing else in this file is missing
	// them, and nothing in Native is, because Native has no sail shader.
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);

	return Out;
}
//END SAILS


PS_OUTPUT ps_main_standart_sails ( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
									uniform const bool use_bumpmap, uniform const bool use_specularfactor, 
									uniform const bool use_specularmap, uniform const bool ps2x, 
									uniform const bool use_aniso, uniform const bool terrain_color_ambient = true )
{ 
	PS_OUTPUT Output;

	float3 normal;
	if(use_bumpmap) {
		normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy) - 1.0f);
	}
	else 
	{
		normal = In.SunLightDir;
	}
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		if((PcfMode == PCF_NVIDIA) || ps2x)		//we have more ins count for shadow, add some ambient factor to sun amount
			sun_amount = 0.05f + GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
	}
		
	//define ambient term:
	const int ambientTermType = ( terrain_color_ambient && (ps2x || !use_specularfactor) ) ? 1 : 0;
	const float3 DirToSky = use_bumpmap ? In.SkyLightDir : float3(0.0f, 0.0f, 1.0f);
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, ((use_bumpmap) ? In.SunLightDir.xyz : -vSunDir), STANDART_WORLD_NORMAL(In, use_bumpmap));
	
	
	float3 aniso_specular = 0;
	if(use_aniso) {
		if(!ps2x){
			GIVE_ERROR_HERE;
		}
		float3 direction = float3(0,1,0);
		aniso_specular  = calculate_hair_specular(normal, direction, ((use_bumpmap) ?  In.SunLightDir : -vSunDir), In.ViewDir, In.Tex0.xy);
	}
		
	if( use_bumpmap) 
	{
		total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
	
		if(ps2x || !use_specularfactor) {
			total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		if(ps2x || !use_specularfactor || (PcfMode == PCF_NONE))
		{
			total_light.rgb += In.VertexLighting;
		}
		#endif
		
		#ifndef USE_LIGHTING_PASS 
			float light_atten = In.PointLightDir.a;
			const int effective_light_index = iLightIndices[0];
			total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index]  * light_atten);
		#endif
	}
	else {
		total_light.rgb += (saturate(dot(-vSunDir, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
		
		if(ambientTermType != 1 && !ps2x) {
			total_light += saturate(dot(-vSkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
		#endif
	}

	if (PcfMode != PCF_NONE)
		Output.RGBColor.rgb = total_light.rgb;
	else
		Output.RGBColor.rgb = min(total_light.rgb, 2.0f);
		
	// Output.RGBColor.rgb = total_light.rgb;	//saturate?
	Output.RGBColor.rgb *= vMaterialColor.rgb;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor.rgb *= tex_col.rgb;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	
	//add specular terms 
	if(use_specularfactor) {
		float4 fSpecular = 0;
		
		float4 specColor = 0.1 * spec_coef * vSpecularColor;
		if(use_specularmap) {
			float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap
			specColor *= spec_tex_factor;
		}
		else //if(use_specular_alpha)	//is that always true?
		{
			specColor *= tex_col.a;
		}
		
#if defined (SHADER_MODEL_3)
		// Schlick's approximation, and the fifth power is the whole shape of it. Taken against
		// the normal rather than the half vector: one dot product for the pixel instead of one
		// per light, it applies to the point lights below for free, and at this strength the
		// difference between the two is not visible. Folded into specColor before either light
		// uses it, so there is one of these per pixel however many lights the surface catches.
		if (bSpecularFresnel)
		{
			float grazing = 1.0f - saturate(dot(normalize(In.ViewDir.xyz), normal));

			specColor *= lerp(1.0f, SPECULAR_FRESNEL_MAX, pow(grazing, 5.0f));
		}
#endif

		float4 sun_specColor = specColor * vSunColor * sun_amount;
		
		//sun specular
		float3 vHalf = normalize( In.ViewDir + ((use_bumpmap) ?  In.SunLightDir : -vSunDir) );
		fSpecular = sun_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
		if(PcfMode != PCF_DEFAULT)	//we have 64 ins limit 
		{
			fSpecular *= In.VertexColor;
		}
		
		if(use_bumpmap) 
		{
			if(PcfMode == PCF_NONE)	//add point lights' specular color for indoors
			{
				fSpecular.rgb += specColor * In.ShadowTexCoord.rgb;	//ShadowTexCoord => point lights specular! (calculate_point_lights_specular)
			}
			
			//add more effects for ps2a version:
			if(ps2x || (PcfMode == PCF_NONE)) {
			
				#ifndef USE_LIGHTING_PASS 
				//effective point light specular
				float light_atten = In.PointLightDir.a;
				const int effective_light_index = iLightIndices[0];
				float4 light_specColor = specColor * vLightDiffuse[effective_light_index] * (light_atten * 0.5); 	//dec. spec term to remove "effective light change" artifacts
				vHalf = normalize( In.ViewDir + In.PointLightDir );
				fSpecular += light_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
				#endif
			}
		}
		else
		{
			fSpecular.rgb += specColor * In.SkyLightDir * 0.1;	//SkyLightDir-> holds lights specular color (calculate_point_lights_specular)
		}
			
		Output.RGBColor += fSpecular;
	}
	else if(use_specularmap) {
		GIVE_ERROR_HERE; 
	}
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);	
	
	
	
	Output.RGBColor.r = 0.9;
	Output.RGBColor.gb = 0.2;
	
	
	//if we dont use alpha channel for specular-> use it for alpha
	Output.RGBColor.a = 1.0 ; //In.VertexColor.a;	//we dont control bUseMotionBlur to fit in 64 instruction
	
	if( (!use_specularfactor) || use_specularmap) {
		Output.RGBColor.a *= tex_col.a;
	}

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
#if defined (SHADER_MODEL_3)
	// Mid grey is a multiplier of one, so this frame shows the DIFFERENCE the cube
	// makes and not the ambient it makes it to. Halved rather than offset so the
	// darkening side shows too: the cube takes light away from a surface facing the
	// dull half of the sky exactly as it adds it to one facing the bright half.
	//
	// After the fog and the gamma deliberately - the question is how much sky this
	// surface catches, and neither of those is part of the answer. The normal is the
	// one this shader's own ambient was computed from, borrowed rather than retyped.
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(STANDART_WORLD_NORMAL(In, use_bumpmap)) * 0.5f;
#endif

	return Output;
}



PS_OUTPUT ps_main_standart ( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
									uniform const bool use_bumpmap, uniform const bool use_specularfactor, 
									uniform const bool use_specularmap, uniform const bool ps2x, 
									uniform const bool use_aniso, uniform const bool terrain_color_ambient = true )
{ 
	PS_OUTPUT Output;

	float3 normal;
	if(use_bumpmap) {
		normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy) - 1.0f);
	}
	else 
	{
		normal = In.SunLightDir;
	}
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		if((PcfMode == PCF_NVIDIA) || ps2x)		//we have more ins count for shadow, add some ambient factor to sun amount
			sun_amount = 0.05f + GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
	}
		
	//define ambient term:
	const int ambientTermType = ( terrain_color_ambient && (ps2x || !use_specularfactor) ) ? 1 : 0;
	const float3 DirToSky = use_bumpmap ? In.SkyLightDir : float3(0.0f, 0.0f, 1.0f);
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, ((use_bumpmap) ? In.SunLightDir.xyz : -vSunDir), STANDART_WORLD_NORMAL(In, use_bumpmap));
	
	
	float3 aniso_specular = 0;
	if(use_aniso) {
		if(!ps2x){
			GIVE_ERROR_HERE;
		}
		float3 direction = float3(0,1,0);
		aniso_specular  = calculate_hair_specular(normal, direction, ((use_bumpmap) ?  In.SunLightDir : -vSunDir), In.ViewDir, In.Tex0.xy);
	}
		
	if( use_bumpmap) 
	{
		total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
	
		if(ps2x || !use_specularfactor) {
			total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		if(ps2x || !use_specularfactor || (PcfMode == PCF_NONE))
		{
			total_light.rgb += In.VertexLighting;
		}
		#endif
		
		#ifndef USE_LIGHTING_PASS 
			float light_atten = In.PointLightDir.a;
			const int effective_light_index = iLightIndices[0];
			total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index]  * light_atten);
		#endif
	}
	else {
		total_light.rgb += (saturate(dot(-vSunDir, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
		
		if(ambientTermType != 1 && !ps2x) {
			total_light += saturate(dot(-vSkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
		#endif
	}
	
	

	if (PcfMode != PCF_NONE)
		Output.RGBColor.rgb = total_light.rgb;
	else
		Output.RGBColor.rgb = min(total_light.rgb, 2.0f);
		
	// Output.RGBColor.rgb = total_light.rgb;	//saturate?
	Output.RGBColor.rgb *= vMaterialColor.rgb;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor.rgb *= tex_col.rgb;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	
	#if defined (SHADER_MODEL_3)
	// Declared out here so the debug view at the end of the shader can reach it. Zero on
	// a surface with no specular term at all, which is the right answer for that surface.
	float3 sky_specular = 0;
#endif

	//add specular terms 
	if(use_specularfactor) {
		float4 fSpecular = 0;
		
		float4 specColor = 0.1 * spec_coef * vSpecularColor;
		// What the map says before the material scales it, kept because the sky highlight
		// below asks a question of it that nothing else does: whether this pixel is metal.
		float specLevel = 1.0f;
		if(use_specularmap) {
			float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap

      specLevel = spec_tex_factor;
			specColor *= spec_tex_factor;
		}
		else //if(use_specular_alpha)	//is that always true?
		{
			specLevel = tex_col.a;
			specColor *= tex_col.a;
		}
		
		float4 sun_specColor = specColor * vSunColor * sun_amount;
		
		//sun specular
		float3 vHalf = normalize( In.ViewDir + ((use_bumpmap) ?  In.SunLightDir : -vSunDir) );
		fSpecular = sun_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);

#if defined (SHADER_MODEL_3)
		// The sky, reflected rather than only scattered. A broad source, so the lobe is widened
		// by fSkySpecularPower - and widening a lobe has to DIM it, which is what the energy
		// ratio below does: a Blinn lobe normalises as (n + 8) / 8pi, so spreading the highlight
		// over a wider cone while leaving its peak where it was would hand it light it has no
		// right to.
		//
		// Not multiplied by sun_amount, deliberately: a wall in the sun's shadow still faces the
		// sky, and the sky's diffuse term is treated the same way.
		if (bSkyLightSpecular)
		{
			float3 vSkyHalf = normalize( In.ViewDir.xyz + ((use_bumpmap) ? In.SkyLightDir.xyz : -vSkyLightDir.xyz) );
			float skyPower = fMaterialPower * fSkySpecularPower;

			sky_specular = (specColor * vSkyLightColor
				* ((skyPower + 8.0f) / (fMaterialPower + 8.0f))
				* pow( saturate(dot(vSkyHalf, normal)), skyPower )).rgb;

			// And which way it is pointing, where the engine has baked the sky. The lobe says how
			// much sky this surface catches; the cube says what that sky looks like in the
			// direction the surface actually mirrors - the whole difference between a helmet that
			// reads as metal and one that reads as grey paint. It multiplies, and the cube arrives
			// divided by its own average, so the direction is new and the amount of light is not.
			if (vWse2SkyCube[9].w > 0.0f)
			{
				float3 worldNormal = STANDART_WORLD_NORMAL(In, use_bumpmap);
				float3 worldView = normalize(vCameraPos.xyz - In.WorldPos.xyz);
				float3 worldReflect = reflect(-worldView, normalize(worldNormal));
				float3 mirrored = fog_the_mirror(get_sky_cube_reflection(worldReflect, get_sky_cube_roughness()));

				sky_specular *= lerp(1.0f, mirrored, vWse2SkyCube[9].w);
			}

			// And only where the artist drew metal, which is a decision rather than physics. The
			// only thing in the data that separates metal from the rest is how bright the specular
			// map is, and the two clusters are about five times apart. At zero this is what the
			// highlight was, on everything the module called shiny.
			float metal = lerp(1.0f, smoothstep(0.10f, 0.30f, specLevel), fSkySpecularMetal);

			sky_specular *= metal;

			// And what the surface reflected it did not scatter: the highlight was otherwise
			// adding on top of a diffuse that already had the sky's light in it, counting the same
			// light twice. The share is the highlight over the light that made it.
			float3 skyShare = saturate(sky_specular / max(vSkyLightColor.rgb, 0.0001f));

			Output.RGBColor.rgb *= 1.0f - skyShare;
			fSpecular.rgb += sky_specular;
		}
#endif

		if(PcfMode != PCF_DEFAULT)	//we have 64 ins limit 
		{
			fSpecular *= In.VertexColor;
		}
		
		if(use_bumpmap) 
		{
			if(PcfMode == PCF_NONE)	//add point lights' specular color for indoors
			{
				fSpecular.rgb += specColor * In.ShadowTexCoord.rgb;	//ShadowTexCoord => point lights specular! (calculate_point_lights_specular)
			}
			
			//add more effects for ps2a version:
			if(ps2x || (PcfMode == PCF_NONE)) {
			
				#ifndef USE_LIGHTING_PASS 
				//effective point light specular
				float light_atten = In.PointLightDir.a;
				const int effective_light_index = iLightIndices[0];
				float4 light_specColor = specColor * vLightDiffuse[effective_light_index] * (light_atten * 0.5); 	//dec. spec term to remove "effective light change" artifacts
				vHalf = normalize( In.ViewDir + In.PointLightDir );
				fSpecular += light_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
				#endif
			}
		}
		else
		{
			fSpecular.rgb += specColor * In.SkyLightDir * 0.1;	//SkyLightDir-> holds lights specular color (calculate_point_lights_specular)
		}
			
		Output.RGBColor += fSpecular;
	}
	else if(use_specularmap) {
		GIVE_ERROR_HERE; 
	}
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);	
	
	
	//if we dont use alpha channel for specular-> use it for alpha
	Output.RGBColor.a = In.VertexColor.a;	//we dont control bUseMotionBlur to fit in 64 instruction
	
	if( (!use_specularfactor) || use_specularmap) {
		Output.RGBColor.a *= tex_col.a;
	}

#if defined (SHADER_MODEL_3)
	// Blood multiplies rather than paints, and that is not a shortcut. A stain soaks into
	// the material, so the weave of the cloth and the grain of the hide go on showing
	// through it; a layer of blood coloured light over the top was tried and read as paint,
	// bright scarlet and flat, because it wipes that texture out.
	//
	// The price of a filter is that it can only subtract: on a chestnut horse, which has
	// little green or blue to remove, the mark comes out dark rather than red. That is the
	// lesser of the two faults and, for a clot on a dark hide, arguably not one.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.Tex0.zw, In.WorldPos.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
#if defined (SHADER_MODEL_3)
	// Mid grey is a multiplier of one, so this frame shows the DIFFERENCE the cube
	// makes and not the ambient it makes it to. Halved rather than offset so the
	// darkening side shows too: the cube takes light away from a surface facing the
	// dull half of the sky exactly as it adds it to one facing the bright half.
	//
	// After the fog and the gamma deliberately - the question is how much sky this
	// surface catches, and neither of those is part of the answer. The normal is the
	// one this shader's own ambient was computed from, borrowed rather than retyped.
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(STANDART_WORLD_NORMAL(In, use_bumpmap)) * 0.5f;
#endif

#if defined (SHADER_MODEL_3)
	// The sky highlight on its own, everything else black. A term this soft does not
	// read against a lit scene.
	if (bSkyLightSpecularDebug)
		Output.RGBColor.rgb = sky_specular;
#endif

	return Output;
}





PS_OUTPUT ps_main_standart_fresnel ( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
									uniform const bool use_bumpmap, uniform const bool use_specularfactor, 
									uniform const bool use_specularmap, uniform const bool ps2x, 
									uniform const bool use_aniso, uniform const bool terrain_color_ambient = true )
{ 
	PS_OUTPUT Output;

	float3 normal;
	if(use_bumpmap) {
		normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy) - 1.0f);
	}
	else 
	{
		normal = In.SunLightDir;
	}
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		if((PcfMode == PCF_NVIDIA) || ps2x)		//we have more ins count for shadow, add some ambient factor to sun amount
			sun_amount = 0.05f + GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
	}
		
	//define ambient term:
	const int ambientTermType = ( terrain_color_ambient && (ps2x || !use_specularfactor) ) ? 1 : 0;
	const float3 DirToSky = use_bumpmap ? In.SkyLightDir : float3(0.0f, 0.0f, 1.0f);
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, ((use_bumpmap) ? In.SunLightDir.xyz : -vSunDir), STANDART_WORLD_NORMAL(In, use_bumpmap));
	
	
	float3 aniso_specular = 0;
	if(use_aniso) {
		if(!ps2x){
			GIVE_ERROR_HERE;
		}
		float3 direction = float3(0,1,0);
		aniso_specular  = calculate_hair_specular(normal, direction, ((use_bumpmap) ?  In.SunLightDir : -vSunDir), In.ViewDir, In.Tex0.xy);
	}
		
	if( use_bumpmap) 
	{
		total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
	
		if(ps2x || !use_specularfactor) {
			total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		if(ps2x || !use_specularfactor || (PcfMode == PCF_NONE))
		{
			total_light.rgb += In.VertexLighting;
		}
		#endif
		
		#ifndef USE_LIGHTING_PASS 
			float light_atten = In.PointLightDir.a;
			const int effective_light_index = iLightIndices[0];
			total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index]  * light_atten);
		#endif
	}
	else {
		total_light.rgb += (saturate(dot(-vSunDir, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
		
		if(ambientTermType != 1 && !ps2x) {
			total_light += saturate(dot(-vSkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
		#endif
	}
	
	
		
	//FRESNEL
	float3 vView = normalize(In.ViewDir);
	float3 fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel* fresnel * fresnel * fresnel);
	fresnel *= 4.0;
	total_light.rgb += total_light*fresnel; 
	fresnel = pow(fresnel,2);
	total_light.rgb += 0.020*(total_light*fresnel); 
//	total_light = saturate(total_light);
///////////	

	
	

	if (PcfMode != PCF_NONE)
		Output.RGBColor.rgb = total_light.rgb;
	else
		Output.RGBColor.rgb = min(total_light.rgb, 2.0f);
		
	// Output.RGBColor.rgb = total_light.rgb;	//saturate?
	Output.RGBColor.rgb *= vMaterialColor.rgb;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor.rgb *= tex_col.rgb;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	
	//add specular terms 
	if(use_specularfactor) {
		float4 fSpecular = 0;
		
		float4 specColor = 0.1 * spec_coef * vSpecularColor;
		if(use_specularmap) {
			float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap
			specColor *= spec_tex_factor;
		}
		else //if(use_specular_alpha)	//is that always true?
		{
			specColor *= tex_col.a;
		}
		
		float4 sun_specColor = specColor * vSunColor * sun_amount;
		
		//sun specular
		float3 vHalf = normalize( In.ViewDir + ((use_bumpmap) ?  In.SunLightDir : -vSunDir) );
		fSpecular = sun_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
		if(PcfMode != PCF_DEFAULT)	//we have 64 ins limit 
		{
			fSpecular *= In.VertexColor;
		}
		
		if(use_bumpmap) 
		{
			if(PcfMode == PCF_NONE)	//add point lights' specular color for indoors
			{
				fSpecular.rgb += specColor * In.ShadowTexCoord.rgb;	//ShadowTexCoord => point lights specular! (calculate_point_lights_specular)
			}
			
			//add more effects for ps2a version:
			if(ps2x || (PcfMode == PCF_NONE)) {
			
				#ifndef USE_LIGHTING_PASS 
				//effective point light specular
				float light_atten = In.PointLightDir.a;
				const int effective_light_index = iLightIndices[0];
				float4 light_specColor = specColor * vLightDiffuse[effective_light_index] * (light_atten * 0.5); 	//dec. spec term to remove "effective light change" artifacts
				vHalf = normalize( In.ViewDir + In.PointLightDir );
				fSpecular += light_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
				#endif
			}
		}
		else
		{
			fSpecular.rgb += specColor * In.SkyLightDir * 0.1;	//SkyLightDir-> holds lights specular color (calculate_point_lights_specular)
		}
			
		Output.RGBColor += fSpecular;
	}
	else if(use_specularmap) {
		GIVE_ERROR_HERE; 
	}
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);	
	
	
	//if we dont use alpha channel for specular-> use it for alpha
	Output.RGBColor.a = In.VertexColor.a;	//we dont control bUseMotionBlur to fit in 64 instruction
	
	if( (!use_specularfactor) || use_specularmap) {
		Output.RGBColor.a *= tex_col.a;
	}

#if defined (SHADER_MODEL_3)
	// Blood multiplies rather than paints, and that is not a shortcut. A stain soaks into
	// the material, so the weave of the cloth and the grain of the hide go on showing
	// through it; a layer of blood coloured light over the top was tried and read as paint,
	// bright scarlet and flat, because it wipes that texture out.
	//
	// The price of a filter is that it can only subtract: on a chestnut horse, which has
	// little green or blue to remove, the mark comes out dark rather than red. That is the
	// lesser of the two faults and, for a clot on a dark hide, arguably not one.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.Tex0.zw, In.WorldPos.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
#if defined (SHADER_MODEL_3)
	// Mid grey is a multiplier of one, so this frame shows the DIFFERENCE the cube
	// makes and not the ambient it makes it to. Halved rather than offset so the
	// darkening side shows too: the cube takes light away from a surface facing the
	// dull half of the sky exactly as it adds it to one facing the bright half.
	//
	// After the fog and the gamma deliberately - the question is how much sky this
	// surface catches, and neither of those is part of the answer. The normal is the
	// one this shader's own ambient was computed from, borrowed rather than retyped.
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(STANDART_WORLD_NORMAL(In, use_bumpmap)) * 0.5f;
#endif

	return Output;
}









PS_OUTPUT ps_main_standart_old_good( VS_OUTPUT_STANDART In, uniform const int PcfMode, uniform const bool use_specularmap, uniform const bool use_aniso )
{
	PS_OUTPUT Output;
	
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		sun_amount = 0.03f + GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
	}

	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy) - 1.0f);
	
	//define ambient term:
	static const int ambientTermType = 1;
	float3 DirToSky = In.SkyLightDir.xyz;
	// This one always has a normal map - it is the horse family - so it asks for the packed
	// normal unconditionally rather than through a flag it does not carry.
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, In.SunLightDir.xyz, STANDART_WORLD_NORMAL(In, true));
	
	float4 specColor = vSunColor * (vSpecularColor*0.1);
	if(use_specularmap) {
		float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap
		specColor *= spec_tex_factor;
	}
	
	float3 vHalf = normalize(In.ViewDir + In.SunLightDir);
	float4 fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower); // saturate(dot(In.SunLightDir, normal));
	
	
	if(use_aniso) {
		float3 tangent_ = float3(0,1,0);
		fSpecular.rgb += calculate_hair_specular(normal, tangent_, In.SunLightDir, In.ViewDir, In.Tex0.xy);
	}
	else {
		fSpecular.rgb *= spec_coef;
	}
	
		
	total_light += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + fSpecular) * sun_amount * vSunColor;
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
	
	
	#ifndef USE_LIGHTING_PASS 
	float light_atten = In.PointLightDir.a;
	const int effective_light_index = iLightIndices[0];
	total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * vLightDiffuse[effective_light_index]  * light_atten;
	#endif
	
	#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
	#endif
	

	Output.RGBColor.rgb = total_light.rgb; //saturate(total_light.rgb);	//false!
	Output.RGBColor.a = 1.0f;
	Output.RGBColor *= vMaterialColor;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);	
	Output.RGBColor.a = In.VertexColor.a * tex_col.a;

#if defined (SHADER_MODEL_3)
	// The same blood as ps_main_standart, which is the shader every aniso technique -
	// and so every horse - comes to instead.
	//
	// It multiplies rather than paints, and that is not a shortcut. A stain soaks into
	// the material, so the weave of the cloth and the grain of the hide go on showing
	// through it; a layer of blood coloured light over the top was tried and read as
	// paint, bright scarlet and flat, because it wipes that texture out.
	//
	// The price of a filter is that it can only subtract: on a chestnut horse, which
	// has little green or blue to remove, the mark comes out dark rather than red.
	// That is the lesser of the two faults and, for a clot on a dark hide, arguably
	// not one at all.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.Tex0.zw, In.WorldPos.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	SHARPEN_ALPHA_TEST(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
#if defined (SHADER_MODEL_3)
	// Mid grey is a multiplier of one, so this frame shows the DIFFERENCE the cube
	// makes and not the ambient it makes it to. Halved rather than offset so the
	// darkening side shows too: the cube takes light away from a surface facing the
	// dull half of the sky exactly as it adds it to one facing the bright half.
	//
	// After the fog and the gamma deliberately - the question is how much sky this
	// surface catches, and neither of those is part of the answer. The normal is the
	// one this shader's own ambient was computed from, borrowed rather than retyped.
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(STANDART_WORLD_NORMAL(In, true)) * 0.5f;
#endif

	return Output;
}

#ifdef USE_PRECOMPILED_SHADER_LISTS
																		//use_bumpmap, use_skinning, 
VertexShader standart_vs_noshadow[] = { compile VS_PROFILE vs_main_standart(PCF_NONE, 0,0), 
										compile VS_PROFILE vs_main_standart(PCF_NONE, 0,1), 
										compile VS_PROFILE vs_main_standart(PCF_NONE, 1,0), 
										compile VS_PROFILE vs_main_standart(PCF_NONE, 1,1)};
										
VertexShader standart_vs_default[] = { 	compile VS_PROFILE vs_main_standart(PCF_DEFAULT, 0,0), 
										compile VS_PROFILE vs_main_standart(PCF_DEFAULT, 0,1), 
										compile VS_PROFILE vs_main_standart(PCF_DEFAULT, 1,0), 
										compile VS_PROFILE vs_main_standart(PCF_DEFAULT, 1,1)};
										                            
VertexShader standart_vs_nvidia[] = { 	compile VS_PROFILE vs_main_standart(PCF_NVIDIA, 0,0), 	//ps_main_standart compiled versions?!
										compile VS_PROFILE vs_main_standart(PCF_NVIDIA, 0,1), 
										compile VS_PROFILE vs_main_standart(PCF_NVIDIA, 1,0), 
										compile VS_PROFILE vs_main_standart(PCF_NVIDIA, 1,1)};
										
#define DEFINE_STANDART_TECHNIQUE(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor)	\
				technique tech_name	\
				{ pass P0 { VertexShader = standart_vs_noshadow[(2*use_bumpmap) + use_skinning]; \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso, terraincolor);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = standart_vs_default[(2*use_bumpmap) + use_skinning]; \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso, terraincolor);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = standart_vs_nvidia[(2*use_bumpmap) + use_skinning]; \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} }  \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

							
#define DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
				
////FRESNEL				
#define DEFINE_STANDART_TECHNIQUE_HIGH_FRESNEL(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
//////
				
#define DEFINE_STANDART_TECHNIQUE_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } //lighting?
							
							
#define DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } 

//FOR SAILS SAME AS STANDART_TECHNIQUE_HIGH but uses vertex shader vs_main_standart_sails
#define DEFINE_STANDART_TECHNIQUE_HIGH_SAILS(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)							
				
#else 

#define DEFINE_STANDART_TECHNIQUE(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} }  \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

							

#define DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

				
///FRESNEL				
#define DEFINE_STANDART_TECHNIQUE_HIGH_FRESNEL(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
/////////////////						

				
#define DEFINE_STANDART_TECHNIQUE_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, false); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } // lighting?
							
							
#define DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } 

#define DEFINE_STANDART_TECHNIQUE_HIGH_SAILS(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_NONE, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_DEFAULT, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_sails(PCF_NVIDIA, use_bumpmap, use_skinning); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_fresnel(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

				
#endif //USE_PRECOMPILED_SHADER_LISTS


DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospecmap, 				true, false, true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_specmap, 				true, false, true, true,  false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_nospecmap, 				true, true,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_specmap, 					true, true,  true, true,  false, true)
                        
//high versions: 
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_nospecmap_high, 		true, true,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_specmap_high, 		true, true,  true, true , false, true)

//fresnel
DEFINE_STANDART_TECHNIQUE_HIGH_FRESNEL(standart_skin_bump_specmap_high_fresnel, 		true, true,  true, true , false, true)
///

DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospecmap_high, 	true, false,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_specmap_high, 		true, false,  true, true , false, true)
           
//SAILS - SAME AS ABOVE BASICALLY BUT WITH MOVEMENT		   
DEFINE_STANDART_TECHNIQUE_HIGH_SAILS (standart_noskin_bump_specmap_high_sails, 		true, false,  true, true , false, true)			
//-----------------------------------------------
//nobump versions:
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospecmap, 			false, false, true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_specmap, 				false, false, true, true , false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_nospecmap, 				false,  true, true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_specmap, 				false,  true, true, true , false, true)
                                                                                        
//-----------------------------------------------
//nospec versions:
//
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospec, 				false, false, false, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospec, 				true,  false, false, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospec_noterraincolor, 	true,  false, false, false, false, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_nospec, 				false,  true, false, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_nospec, 					true,   true, false, false, false, true)
                                                                                         
//nospec_high
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospec_high, 				true, false, false, false, false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospec_high_noterraincolor,true, false, false, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_nospec_high, 				true,  true, false, false, false, true)


///--------
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospecmap_Instanced, 					true, false, true, false, false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_specmap_Instanced, 					false, false, true, true , false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_specmap_Instanced, 					true, false, true, true,  false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_nospecmap_Instanced, 				false, false, true, false, false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospec_high_Instanced, 				true, false, false, false, false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospec_high_noterraincolor_Instanced, true, false, false, false, false, false)

DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bump_specmap_high_Instanced, 		true, false,  true, true , false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bump_nospecmap_high_Instanced, 	true, false,  true, false, false)

//aniso versions:       
// technique nospecular_skin_bumpmap_high_aniso
technique standart_skin_bump_nospecmap_high_aniso
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, true, true);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_NONE, false, true);
	}
}
technique standart_skin_bump_nospecmap_high_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, true, true);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_DEFAULT, false, true);
	}
}
technique standart_skin_bump_nospecmap_high_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, true, true);
		//PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_old_good(PCF_NVIDIA, false, true);
	}
}

// technique specular_skin_bumpmap_high_aniso
technique standart_skin_bump_specmap_high_aniso
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, true, true);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, true, true, true, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_NONE, true, true);
	}
}
technique standart_skin_bump_specmap_high_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, true, true);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, true, true, true, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_DEFAULT, true, true);
	}
}
technique standart_skin_bump_specmap_high_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, true, true);
		//PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, true, true, true, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_old_good(PCF_NVIDIA, true, true);
	}
}


// !  technique specular_diffuse -> standart_noskin_nobump_specmap
// !  technique specular_diffuse_skin -> standart_skin_nobump_specmap
// !  technique specular_alpha -> standart_noskin_nobump_nospecmap
// !  technique specular_alpha_skin -> standart_skin_nobump_nospecmap
////////////////////////////
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef HAIR_SHADERS

struct VS_OUTPUT_SIMPLE_HAIR
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
};

VS_OUTPUT_SIMPLE_HAIR vs_hair (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SIMPLE_HAIR, Out);
	
	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, true, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = vColor * diffuse_light;

	//shadow mapping variables
	float wNdotSun = dot(vWorldN, -vSunDir);
	Out.SunLight =  max(0.2f * (wNdotSun + 0.9f),wNdotSun) * vSunColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_hair(VS_OUTPUT_SIMPLE_HAIR In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
	float4 tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
	
	float4 final_col;
	
	INPUT_TEX_GAMMA(tex1_col.rgb);
	
	final_col = tex1_col * vMaterialColor;
	
	float alpha = saturate(((2.0f * vMaterialColor2.a ) + tex2_col.a) - 1.9f);
	final_col.rgb *= (1.0f - alpha);
	final_col.rgb += tex2_col.rgb * alpha;
	
	//    tex_col = tex2_col * vMaterialColor2.a + tex1_col * (1.0f - vMaterialColor2.a);
	
	
	float4 total_light = In.Color;
	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		total_light.rgb += In.SunLight.rgb * sun_amount;
	}
	else
	{
		total_light.rgb += In.SunLight.rgb;
	}
	Output.RGBColor =  final_col * total_light;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(hair_shader, vs_hair, ps_hair)


struct VS_INPUT_HAIR
{
	float4 vPosition : POSITION;
	float3 vNormal : NORMAL;
	float3 vTangent : BINORMAL;
	
	float2 tc : TEXCOORD0;
	float4 vColor : COLOR0;
};
struct VS_OUTPUT_HAIR
{
	float4 Pos					: POSITION;
	float2 Tex0					: TEXCOORD0;
	
	float4 VertexLighting		: TEXCOORD1;
	
	float3 viewVec				: TEXCOORD2;
	float3 normal				: TEXCOORD3;
	float3 tangent				: TEXCOORD4;
	float4 VertexColor			: COLOR0;
	
	
	float4 ShadowTexCoord		: TEXCOORD6;
	float2 ShadowTexelPos		: TEXCOORD7;
	float  Fog				    : FOG;
#if defined (SHADER_MODEL_3)
	// Where the strongest lamp is from this vertex, in world space and as a VECTOR rather
	// than a direction: the pixel shader wants the distance too, and a distance recomputed
	// from the interpolated vector keeps the bright spot of a torch half a metre from a
	// head inside the triangle it belongs to instead of sliding it to a corner.
	float3 PointLightVec	: TEXCOORD5;
#endif
};

VS_OUTPUT_HAIR vs_hair_aniso (uniform const int PcfMode, VS_INPUT_HAIR In)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_HAIR, Out);

	float4 vWorldPosi = (float4)mul(matWorld,In.vPosition);
	float2 Period = float2(25,20);
	float2 Amplitude = float2(0.01,0.008);
	if (In.vPosition.y < 0.08)
	{
	In.vPosition.x = In.vPosition.x + Amplitude.x * sin(Period.x *  In.vPosition.y + 2*time_var); //
	In.vPosition.z = In.vPosition.z + Amplitude.y * sin(Period.y *  In.vPosition.y + 2*time_var); //
	}
	else if (In.vPosition.z > 0.085)
	{
	In.vPosition.x = In.vPosition.x + (Amplitude.y*0.35) * sin(Period.x *  In.vPosition.y + 1.7*time_var); //
	In.vPosition.y = In.vPosition.y + (Amplitude.y*0.2) * sin(Period.y *  In.vPosition.z + 1*time_var); //
	}
	Out.Pos = mul(matWorldViewProj, In.vPosition);

	float4 vWorldPos = (float4)mul(matWorld,In.vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, In.vNormal)); //normal in world space

	float3 P = mul(matWorldView, In.vPosition); //position in view space

	float2 sintc = In.tc + 0.01*float2(sin(Period.x *  In.tc.y + 1.5*time_var),0);
	Out.Tex0 = sintc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, true, false);
	#endif
	
	//apply material color
	Out.VertexLighting = saturate(In.vColor * diffuse_light);
	
	Out.VertexColor = In.vColor;
	
	if(true) {
		float3 Pview = vCameraPos - vWorldPos;
		Out.normal = normalize( mul( matWorld, In.vNormal ) );
		Out.tangent = normalize( mul( matWorld, In.vTangent ) );
		Out.viewVec = normalize( Pview );
	}
	
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#if defined (SHADER_MODEL_3)
	// One lamp, not the sum: a streak is made by a single light, and four of them
	// summed give a smear with no direction in it. Zero when the engine sent none,
	// and then the pixel shader drops the term.
	Out.PointLightVec = (iLightPointCount > 0)
		? vLightPosDir[iLightIndices[0]] - vWorldPos.xyz
		: float3(0.0f, 0.0f, 0.0f);
#endif

	return Out;
}


VS_OUTPUT_HAIR vs_hair_aniso_static (uniform const int PcfMode, VS_INPUT_HAIR In)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_HAIR, Out);

	float2 Period = float2(25,20);

	Out.Pos = mul(matWorldViewProj, In.vPosition);

	float4 vWorldPos = (float4)mul(matWorld,In.vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, In.vNormal)); //normal in world space

	float3 P = mul(matWorldView, In.vPosition); //position in view space

	float2 sintc = In.tc + 0.01*float2(sin(Period.x *  In.tc.y + 1.5*time_var),0);
	Out.Tex0 = sintc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, true, false);
	#endif
	
	//apply material color
	Out.VertexLighting = saturate(In.vColor * diffuse_light);
	
	Out.VertexColor = In.vColor;
	
	if(true) {
		float3 Pview = vCameraPos - vWorldPos;
		Out.normal = normalize( mul( matWorld, In.vNormal ) );
		Out.tangent = normalize( mul( matWorld, In.vTangent ) );
		Out.viewVec = normalize( Pview );
	}
	
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#if defined (SHADER_MODEL_3)
	// One lamp, not the sum: a streak is made by a single light, and four of them
	// summed give a smear with no direction in it. Zero when the engine sent none,
	// and then the pixel shader drops the term.
	Out.PointLightVec = (iLightPointCount > 0)
		? vLightPosDir[iLightIndices[0]] - vWorldPos.xyz
		: float3(0.0f, 0.0f, 0.0f);
#endif

	return Out;
}


PS_OUTPUT ps_hair_aniso(VS_OUTPUT_HAIR In, uniform const int PcfMode)
{
	PS_OUTPUT Output;

	//vMaterialColor2.a -> age slider 0..1
	//vMaterialColor -> hair color
	
	float3 lightDir = -vSunDir;
	float3 hairBaseColor = vMaterialColor.rgb;


	// diffuse term
	float3 diffuse = hairBaseColor * vSunColor.rgb * In.VertexColor.rgb * HairDiffuseTerm(In.normal, lightDir);
			

	float4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex1_col.rgb);
	float4 tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
	float alpha = saturate(((2.0f * vMaterialColor2.a ) + tex2_col.a) - 1.9f);
	
	float4 final_col = tex1_col;
	final_col.rgb *= hairBaseColor;
	final_col.rgb *= (1.0f - alpha);
	final_col.rgb += tex2_col.rgb * alpha;
		
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		 sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	
	float3 specular = calculate_hair_specular(In.normal, In.tangent, lightDir, In.viewVec, In.Tex0);
	
	float4 total_light = vAmbientColor;
	total_light.rgb += (((diffuse + specular) * sun_amount));
	
	//float4 total_light = vAmbientColor;
	//total_light.rgb += diffuse+ * sun_amount;
	total_light.rgb += In.VertexLighting.rgb;
	
#if defined (SHADER_MODEL_3)
	// A lamp's own streak. NOT multiplied by sun_amount: the weapon highlight was dark beside a
	// torch because the whole specular was multiplied by the SUN's shadow term, so a lamp was
	// being put out by the absence of the very thing it stands in for.
	//
	// Inside total_light, so the hair's own colour modulates this exactly as it modulates the
	// sun's streak. Physically a highlight should carry none of the strand's colour, but the sun
	// term here has been tinted by it since retail, and a lamp streak behaving differently from
	// a sun streak on one head would read as a fault long before the physics would.
	float3 lampSpecular = 0.0f;

	if (fWse2HairLampSpecular > 0.0f && iLightPointCount > 0)
	{
		const int lamp = iLightIndices[0];

		// Guarded rather than trusted: a lamp can sit exactly on a vertex, and one over zero
		// would take the whole head with it.
		float LD = max(dot(In.PointLightVec, In.PointLightVec), 0.0001f);
		float3 L = In.PointLightVec * rsqrt(LD);
		float atten = point_light_window(LD, vLightRangeSqInv[lamp]) / LD;

		lampSpecular = calculate_hair_specular(In.normal, In.tangent, L, In.viewVec,
			In.Tex0, vLightDiffuse[lamp].rgb * (atten * fWse2HairLampSpecular));

		total_light.rgb += lampSpecular;
	}
#endif

	Output.RGBColor.rgb = total_light * final_col.rgb;

#if defined (SHADER_MODEL_3)
	// The streak on its own. A term this soft does not read against a lit scene.
	if (bWse2HairLampSpecularDebug)
		Output.RGBColor.rgb = lampSpecular;
#endif
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = tex1_col.a * vMaterialColor.a;
	
	Output.RGBColor = saturate(Output.RGBColor);	//do not bloom!	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique hair_shader_aniso
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso(PCF_NONE);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_NONE);
	}
}
technique hair_shader_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso(PCF_DEFAULT);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_DEFAULT);
	}
}
technique hair_shader_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_hair_aniso(PCF_NVIDIA);
		PixelShader = compile PS_PROFILE_EXT ps_hair_aniso(PCF_NVIDIA);
	}
}



technique hair_shader_aniso_static
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso_static(PCF_NONE);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_NONE);
	}
}
technique hair_shader_aniso_static_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso_static(PCF_DEFAULT);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_DEFAULT);
	}
}
technique hair_shader_aniso_static_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_hair_aniso_static(PCF_NVIDIA);
		PixelShader = compile PS_PROFILE_EXT ps_hair_aniso(PCF_NVIDIA);
	}
}



#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef FACE_SHADERS

struct VS_OUTPUT_SIMPLE_FACE
{
	float4 Pos					: POSITION;
	float4 Color					: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
};
VS_OUTPUT_SIMPLE_FACE vs_face (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SIMPLE_FACE, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, true, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = vMaterialColor * vColor * diffuse_light;

	//shadow mapping variables
	float wNdotSun = dot(vWorldN, -vSunDir);
	Out.SunLight =  max(0.2f * (wNdotSun + 0.9f),wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_face(VS_OUTPUT_SIMPLE_FACE In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
	float4 tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
	
	float4 tex_col;
	
	tex_col = tex2_col * In.Color.a + tex1_col * (1.0f - In.Color.a);
	
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor = tex_col * (In.Color + In.SunLight);
	}
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = vMaterialColor.a;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(face_shader, vs_face, ps_face)

DEFINE_LIGHTING_TECHNIQUE(face_shader, 0, 0, 0, 0, 0)

////////////////////////////////////////
struct VS_INPUT_FACE
{
	float4 Position 	: POSITION;
	float2 TC 			: TEXCOORD0; 
	
	float4 VertexColor	: COLOR0; 
	
	float3 Normal 		: NORMAL;
	float3 Tangent 		: TANGENT;
	float3 Binormal 	: BINORMAL;
};
struct VS_OUTPUT_FACE
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;

	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;

	float3 WorldPos             : TEXCOORD1;
	float3 ViewVec              : TEXCOORD2;
	
	float3 SunLightDir			: TEXCOORD3;
	float4 PointLightDir		: TEXCOORD4;
	
	float4 ShadowTexCoord		: TEXCOORD5;
	float2 ShadowTexelPos		: TEXCOORD6;
#ifdef  INCLUDE_VERTEX_LIGHTING
	float3 VertexLighting		: TEXCOORD7;
#endif
};

VS_OUTPUT_STANDART vs_main_standart_face_mod (uniform const int PcfMode, 
										uniform const bool use_bumpmap, 
										uniform const bool use_skinning, 
										float4 vPosition : POSITION, 
										float3 vNormal : NORMAL, 
										float2 tc : TEXCOORD0,  
										float3 vTangent : TANGENT, 
										float3 vBinormal : BINORMAL, 
										float4 vVertexColor : COLOR0, 
										float4 vBlendWeights : BLENDWEIGHT,
										float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_STANDART, Out);

#if defined (SHADER_MODEL_3)
	// The bind pose position for the blood decals, in the components the rest of the
	// family carries it in. Native's packing is not available here - the three spare w it
	// uses are the sky cube's world normal - and this shader already spells Out.Tex0.xy
	// and Out.WorldPos.xyz, so zw and w were untouched.
	Out.Tex0.zw = vPosition.xy;
	Out.WorldPos.w = vPosition.z;
#endif

	
	float4 vObjectPos;
	float3 vObjectN, vObjectT, vObjectB;
	
	if(use_skinning) {
		vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);

		vObjectN = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vNormal) * vBlendWeights.x
							+ mul((float3x3)matWorldArray[vBlendIndices.y], vNormal) * vBlendWeights.y
							+ mul((float3x3)matWorldArray[vBlendIndices.z], vNormal) * vBlendWeights.z
							+ mul((float3x3)matWorldArray[vBlendIndices.w], vNormal) * vBlendWeights.w);

		if(use_bumpmap)
		{
			vObjectT = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vTangent) * vBlendWeights.x
								+ mul((float3x3)matWorldArray[vBlendIndices.y], vTangent) * vBlendWeights.y
								+ mul((float3x3)matWorldArray[vBlendIndices.z], vTangent) * vBlendWeights.z
								+ mul((float3x3)matWorldArray[vBlendIndices.w], vTangent) * vBlendWeights.w);

			vObjectB = cross(vObjectN, vObjectT);
			bool left_handed = (dot(cross(vNormal,vTangent),vBinormal) < 0.0f);
			if(left_handed) {
				vObjectB = -vObjectB;
			}
		}
	}
	else {
		vObjectPos = vPosition;
		
		vObjectN = vNormal;
		if(use_bumpmap) {
			vObjectT = vTangent;
			vObjectB = vBinormal;
		}
	}
		
	float4 vWorldPos = mul(matWorld, vObjectPos);
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Tex0.xy = tc;

	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN));
	
	float3x3 TBNMatrix;
	if(use_bumpmap) {
		float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vObjectT));
		TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	}
	

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		#if !defined (SHADER_MODEL_3)
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
#endif
	}

	if(use_bumpmap) {
		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
#if defined (SHADER_MODEL_3)
		// The world normal, split across the three spare components. In this branch and not in
		// the one below it, because there SunLightDir carries the normal whole.
		Out.SunLightDir.w = vWorldN.x;
		Out.SkyLightDir.w = vWorldN.y;
		Out.ViewDir.w = vWorldN.z;
#endif
	} else {
		Out.SunLightDir.xyz = vWorldN;
	}
	Out.VertexColor = vVertexColor;
	
	
	//point lights
	#ifdef INCLUDE_VERTEX_LIGHTING
	Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos, vWorldN, true, true);
	#endif
	
	
	#ifndef USE_LIGHTING_PASS 
	const int effective_light_index = iLightIndices[0];
	float3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
	float LD = dot(point_to_light, point_to_light);
	Out.PointLightDir.a = saturate(1.0f/LD);	//prevent bloom for 1 meters
	
	if(use_bumpmap) {
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
	} else {
		Out.PointLightDir.xyz = normalize(point_to_light);
	}
	#endif
	
	
	if(use_bumpmap) {
		Out.ViewDir.xyz =  mul(TBNMatrix, normalize(vCameraPos.xyz - vWorldPos.xyz));
	}
	else {
		Out.ViewDir.xyz =  normalize(vCameraPos.xyz - vWorldPos.xyz);
	}
	
	float3 P = mul(matWorldView, vObjectPos); //position in view space
	
	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#if defined (SHADER_MODEL_3)
	Out.WorldPos.xyz = vWorldPos.xyz;
#endif

	return Out;
}

PS_OUTPUT ps_main_standart_face_mod( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
										uniform const bool use_bumpmap, uniform const bool use_ps2a )
{ 
	PS_OUTPUT Output;

	float4 total_light = vAmbientColor;//In.LightAmbient;

	float3 normal;
	
	if(use_bumpmap)
	{
		float3 tex1_norm, tex2_norm;
		tex1_norm = tex2D(NormalTextureSampler, In.Tex0.xy);
		
		if(use_ps2a) {//add old's normal map with ps2a 
			tex2_norm = tex2D(SpecularTextureSampler, In.Tex0.xy);
			normal = lerp(tex1_norm, tex2_norm, In.VertexColor.a);	// blend normals different?
			normal = 2.0f * normal - 1.0f;		
			normal = normalize(normal);
		}
		else {
			normal = (2 * tex1_norm - 1);
		}
	}
	else {
		normal = In.SunLightDir.xyz;
	}
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, STANDART_SHADOW_TEXEL_POS(In));
	}
	
	if(use_bumpmap)
	{
		total_light += face_NdotL(In.SunLightDir.xyz, normal.xyz) * sun_amount * vSunColor;
		if(use_ps2a) {
			total_light += face_NdotL(In.SkyLightDir.xyz, normal.xyz) * vSkyLightColor;
		}
	}
	else 
	{
		total_light += face_NdotL(-vSunDir, normal.xyz) * sun_amount * vSunColor;
		if(use_ps2a) {
			total_light += face_NdotL(-vSkyLightDir, normal.xyz) * vSkyLightColor;
		}
	}

	float3 point_lighting = 0;
	#ifndef USE_LIGHTING_PASS 
		float light_atten = In.PointLightDir.a * 0.9f;
		const int effective_light_index = iLightIndices[0];
		point_lighting += light_atten * face_NdotL(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index];
	#endif
	
	#ifdef INCLUDE_VERTEX_LIGHTING
		if(use_ps2a) { point_lighting += In.VertexLighting; }
	#endif
	total_light.rgb += point_lighting;

	
	float fresnel = 1-(saturate(dot(normal,In.ViewDir)));
	fresnel = fresnel + (0.55*pow(fresnel,4));

	float lightintensity = dot(total_light.rgb, float3(0.3, 0.59, 0.11));
	lightintensity = max(lightintensity,0.10);
	lightintensity = min(lightintensity,0.75);
	fresnel = fresnel*lightintensity;
	
	float3 skinlight =  float3(0.73,0.2,0.13);
	float3 greyskinlight = dot(skinlight.rgb, float3(0.3, 0.59, 0.11));
	skinlight = lerp(greyskinlight,skinlight,0.75);
	skinlight = skinlight *fresnel;
	total_light.rgb += max(0,skinlight);
	
	
	if (PcfMode != PCF_NONE)
		Output.RGBColor.rgb = total_light.rgb;
	else
		Output.RGBColor.rgb = min(total_light.rgb, 2.0f);
		
	// Output.RGBColor.rgb = total_light.rgb;
	
	
	
	
	
	
	
	float4 tex1_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	float4 tex2_col = tex2D(Diffuse2Sampler, In.Tex0.xy);
	float4 tex_col = lerp(tex1_col, tex2_col, In.VertexColor.a);
	
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	Output.RGBColor *= tex_col;
	Output.RGBColor.rgb *= (In.VertexColor.rgb * vMaterialColor.rgb);
	
	if(use_ps2a) {
		float fSpecular = 0;
		
		float4 specColor =  vSpecularColor * vSunColor;	//float4(1.0, 0.9, 0.8, 1.0) * 2;//
		if(false) {	//we dont have specularmap yet-> used for normalmap2
			specColor *= tex2D(SpecularTextureSampler, In.Tex0.xy);
		}
		
		float3 vHalf = normalize( In.ViewDir + In.SunLightDir );
		fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower) * sun_amount; 
		
		float fresnel = saturate(1.0f - dot(In.ViewDir, normal));
		Output.RGBColor += fresnel * fSpecular;

#if defined (SHADER_MODEL_3)
			// A lamp's highlight on skin. The lobe, the exponent and the fresnel are all still the
			// ones the artists set; what stops being thrown away is which colour the light is.
			//
			// Not multiplied by the sun's shadow term, for the reason the weapon highlight already
			// taught: a lamp must not be put out by the absence of the very thing it stands in for.
			if (fWse2FaceLampSpecular > 0.0f && iLightPointCount > 0)
			{
				const int lamp = iLightIndices[0];
				float3 vHalfLamp = normalize( In.ViewDir + In.PointLightDir.xyz );
				float3 lampSpecular = (vSpecularColor * vLightDiffuse[lamp]).rgb
					* pow( saturate(dot(vHalfLamp, normal)), fMaterialPower)
					* (In.PointLightDir.a * fWse2FaceLampSpecular);

				Output.RGBColor.rgb += fresnel * lampSpecular;
			}
#endif

	}
	

	//Output.RGBColor.rgb = Output.RGBColor.rgb*(1.5*skinlight);
	
	//Output.RGBColor = saturate(Output.RGBColor);
	Output.RGBColor.rgb = saturate( OUTPUT_GAMMA(Output.RGBColor.rgb) );	//do not bloom!
	Output.RGBColor.a = vMaterialColor.a;
	////
	//Output.RGBColor = face_NdotL(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index] * In.PointLightDir.a;
	//Output.RGBColor.rgb += In.VertexLighting;
	//Output.RGBColor.a = 1;

	

	

#if defined (SHADER_MODEL_3)
	// The same stain the rest of the character already takes, and it belongs here
	// because these techniques do not only draw faces: the six vc_body_* materials, war paint
	// among them, sit on them too, so every
	// piece of bare skin an armour leaves open was the one surface in the game a blow
	// could not mark. The hits were arriving all along - drawBlood walks every mesh of
	// the skeleton and asks nothing about its material - and this was the only reader
	// that never looked.
	//
	// After the gamma and before the fog, exactly where ps_main_standart has it, so a
	// stain is the same shade on skin as on the cloth beside it.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.Tex0.zw, In.WorldPos.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

////////////////////
technique face_shader_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, true, false);
	}
}
technique face_shader_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, true, false);

	}
}
technique face_shader_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, true, false);
	}
}
technique face_shader_skin_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, true, false);
	}
}
technique face_shader_skin_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, true, false);
	}
}
technique face_shader_skin_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, true, false);
	}
}

DEFINE_LIGHTING_TECHNIQUE(face_shader_high, 0, 1, 0, 0, 0)	

////////////////////
technique faceshader_high_specular
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, true, true);
	}
}
technique faceshader_high_specular_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, true, true);

	}
}
technique faceshader_high_specular_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, true, true);
	}
}
technique faceshader_skin_high_specular
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, true, true);
	}
}
technique faceshader_skin_high_specular_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, true, true);
	}
}
technique faceshader_skin_high_specular_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, true, true);
	}
}

DEFINE_LIGHTING_TECHNIQUE(faceshader_high_specular, 0, 1, 0, 0, 0)	


////////////////////
technique faceshader_simple
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, false, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, false, false);
	}
}
technique faceshader_simple_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, false, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, false, false);

	}
}
technique faceshader_simple_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, false, false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, false, false);
	}
}
technique faceshader_skin_simple
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, false, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NONE, false, false);
	}
}
technique faceshader_skin_simple_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, false, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_DEFAULT, false, false);
	}
}
technique faceshader_skin_simple_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, false, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_face_mod(PCF_NVIDIA, false, false);
	}
}

DEFINE_LIGHTING_TECHNIQUE(faceshader_high_specular, 0, 1, 0, 0, 0)	

////////////////////////////////////////
VS_OUTPUT vs_main_skin (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES, uniform const int PcfMode, uniform const bool use_blood)
{
	INITIALIZE_OUTPUT(VS_OUTPUT, Out);

#if defined (SHADER_MODEL_3)
	// vPosition is the bind pose already: it is what skinning_deform consumes below and what
	// the engine measured the hit against, so nothing is computed or sent for it.
	if (use_blood)
		Out.BindPos = vPosition.xyz;
#endif

	float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
	
	float3 vObjectN = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vNormal) * vBlendWeights.x
								+ mul((float3x3)matWorldArray[vBlendIndices.y], vNormal) * vBlendWeights.y
								+ mul((float3x3)matWorldArray[vBlendIndices.z], vNormal) * vBlendWeights.z
								+ mul((float3x3)matWorldArray[vBlendIndices.w], vNormal) * vBlendWeights.w);

	float4 vWorldPos = mul(matWorld,vObjectPos);
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN)); //normal in world space

	float3 P = mul(matView, vWorldPos); //position in view space

	Out.Tex0 = tc;

	//light computation
	Out.Color = vAmbientColor;
	//   Out.Color.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	Out.Color += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	#ifndef USE_LIGHTING_PASS
	Out.Color += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif

	//apply material color
	Out.Color *= vMaterialColor * vColor;
	Out.Color = min(1, Out.Color);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = wNdotSun * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

technique skin_diffuse
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_skin(PCF_NONE, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_NONE_blood;
	}
}
technique skin_diffuse_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_skin(PCF_DEFAULT, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_DEFAULT_blood;
	}
}
technique skin_diffuse_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_skin(PCF_NVIDIA, WSE2_AGENT_BLOOD);
		PixelShader = ps_main_compiled_PCF_NVIDIA_blood;
	}
}

DEFINE_LIGHTING_TECHNIQUE(skin_diffuse, 0, 0, 1, 0, 0)	


#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef FLORA_SHADERS

// The sun seen through the leaf. vSunDir points the way the light travels, so the eye
// lies along it when the sun is directly behind the crown and the dot is one; walk
// round the tree and it falls away. No normal is needed and none exists here.
float3 flora_translucency(const float3 vWorldPos)
{
	float3 viewDir = normalize(vCameraPos.xyz - vWorldPos);

	return vSunColor.rgb * (FLORA_TRANSLUCENCY
		* pow(saturate(dot(viewDir, vSunDir)), FLORA_TRANSLUCENCY_POWER));
}

struct VS_OUTPUT_FLORA
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
};

struct VS_OUTPUT_FLORA_NO_SHADOW
{
	float4 Pos					: POSITION;
	float4 Color					: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
};

VS_OUTPUT_FLORA vs_flora(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	float4 vPositionAltered = float4(vPosition.xyz,vPosition.z-0.1);
	float4 ShadowedPos = (float4)mul(matWorld,vPositionAltered);
	
	
	float windAmount = sin(time_var*0.1014) + cos(time_var*0.1413);
    windAmount*=windAmount; 
    float2 treePos = //float2 (matWorld._m03, matWorld._m13) + 
                    vPosition.xy;
    float t2 = time_var + dot( treePos , float2(6.5,4.5)) ;
    float windPhase = sin(t2*3.9)*cos(t2*2.3);
    vPosition.xy += float2(0.018,0.018) // *(vPosition.z+50.0)
				    *windPhase*(windAmount+0.2)
                   *(ShadowedPos.z*0.1); // distance from ground stored in alpha channes with openbrf easteregg! ;)
 	vPosition.z += 0.02 * sin(0.1* vPosition.y + 0.7 * time_var); // NO.1= HEIGHT OF WAVE       NO.2= NUMBER OF WAVES    NO.3= SPEED OF WAVES
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);


	Out.Tex0 = tc;
	//   Out.Color = vColor * vMaterialColor;
	Out.Color = vColor * (vAmbientColor + vSunColor * 0.06f); //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//   Out.Color = vColor * vMaterialColor * (vAmbientColor + vSunColor * 0.15f);
	//shadow mapping variables
	Out.SunLight = (vSunColor * 0.34f)* vMaterialColor * vColor;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


VS_OUTPUT_FLORA vs_flora_Instanced(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0,
								   //instance data:
								   float3   vInstanceData0 : TEXCOORD1,
								   float3   vInstanceData1 : TEXCOORD2,
								   float3   vInstanceData2 : TEXCOORD3,
								   float3   vInstanceData3 : TEXCOORD4)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
	

	
	
	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);

	float4 vWorldPos = (float4)mul(matWorldOfInstance,vPosition);
	Out.Pos = mul(matViewProj, vWorldPos);

	Out.Tex0 = tc;
	//   Out.Color = vColor * vMaterialColor;
	Out.Color = vColor * (vAmbientColor + vSunColor * 0.06f); //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//   Out.Color = vColor * vMaterialColor * (vAmbientColor + vSunColor * 0.15f);
	//shadow mapping variables
	Out.SunLight = (vSunColor * 0.34f)* vMaterialColor * vColor;

	// No height weight here: the instanced path declares no COLOR1 at all, so this one
	// gets the light through the leaf and not the gradient down the plant.
	if (bFloraDirectionalLight)
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
	float3 P = mul(matView, vWorldPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora(VS_OUTPUT_FLORA In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);


	if (PcfMode != PCF_NONE)
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight));
	}

	//Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
    float windAmount = sin(time_var*0.1014) + cos(time_var*0.1413);
    windAmount*=windAmount; 
    float2 treePos = vPosition.xy;
    float t2 = time_var + dot( treePos , float2(6.5,4.5)) ;
    float windPhase = sin(t2*3.9)*cos(t2*2.3);
    vPosition.xy += float2(0.018,0.018) // *(vPosition.z+50.0)
				    *windPhase*(windAmount+0.2)
                   *vColor.w; // distance from ground stored in alpha channes with openbrf easteregg! ;)

	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora_no_shadow(VS_OUTPUT_FLORA_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}





	
	
	

	
//////////
VS_OUTPUT_FLORA vs_grass(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	
	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float timer_variable = tree_rate * time_var;
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	float texcordY = 1-tc.y;
	if ((tc.y < 0.15)||((tc.y > 0.165) && (tc.y < 0.320))||((tc.x > 0.500) && (tc.y > 0.330) && (tc.y < 0.640)))
	{
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.5) * WorldPosition.x + ((0.2*timer_variable))); //
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.76) * WorldPosition.x + ((1.1*timer_variable))); //
	vPosition.z -= 0.1*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	}
	else //vert is a bottom vert
	{
	//vPosition.z += 0.10;
	}
	
	
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Pos = mul(matWorldViewProj, vPosition);
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	//leaf shimmering waving - should be fastish(by altering time vra below (perhaps use the stuff from windyflora
    float2 coords = float2(tc.x,tc.y);
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//! GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;
	Out.Color = vColor * vAmbientColor;

	//shadow mapping variables
	if (PcfMode != PCF_NONE)
	{
		Out.SunLight = (vSunColor * 0.55f) * vMaterialColor * vColor;
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	else
	{
		Out.SunLight = vSunColor * 0.5f * vColor;
	}
	// Added after both branches, and no gradient down the blade: grass is thirty
	// centimetres tall and has no crown to speak of. Backlit it does light up, and a
	// field against a low sun is where that reads most.
	if (bFloraDirectionalLight)
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vColor.rgb;
	//shadow mapping variables end
	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	Out.Color.a = min(1.0f,(1.0f - (d / grass_detail)) * 2.0f);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_grass(VS_OUTPUT_FLORA In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(GrassTextureSampler, In.Tex0);
		float season = GetSeason();
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(Diffuse2Sampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	//    clip(tex_col.a - 0.05f);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight));
	}

	//    	Output.RGBColor = tex_col * (In.Color + In.SunLight);
	//	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_grass_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

	
	
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	Out.Color.a = min(1.0f,(1.0f - (d / grass_detail)) * 2.0f);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_grass_no_shadow(VS_OUTPUT_FLORA_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
			float season = GetSeason();
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(Diffuse2Sampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

DEFINE_TECHNIQUES(flora, vs_flora, ps_flora)

technique flora_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora, 0, 0, 0, 0, 0)


///NEW FLORA SESON SHADER
/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

struct VS_OUTPUT_FLORA_SEASON
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
};

struct VS_OUTPUT_FLORA_SEASON_NO_SHADOW
{
	float4 Pos					: POSITION;
	float4 Color					: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
};

VS_OUTPUT_FLORA_SEASON vs_flora_season(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_SEASON, Out);

	
	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float timer_variable = tree_rate * time_var;
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.5) * WorldPosition.x + ((0.2*timer_variable))); //
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.76) * WorldPosition.x + ((1.1*timer_variable))); //
	
	
	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));

	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	//leaf shimmering waving - should be fastish(by altering time vra below (perhaps use the stuff from windyflora
    float2 coords = float2(tc.x,tc.y);
	coords.x = tc.x + ((WindFactor*1.5*(0.033* (1-tc.y))) * sin(5 * (1-tc.y) + 1.75*timer_variable)); //
	coords.x = coords.x + ((WindFactor*1.5*(0.10* (1-tc.y))) * sin(5 * (1-tc.y) + 0.25*timer_variable)); //
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//! GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!
	
	Out.Tex0 = coords;
	//   Out.Color = vColor * vMaterialColor;
	Out.Color = vColor * (vAmbientColor + vSunColor * 0.06f); //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//   Out.Color = vColor * vMaterialColor * (vAmbientColor + vSunColor * 0.15f);
	//shadow mapping variables
	Out.SunLight = (vSunColor * 0.34f)* vMaterialColor * vColor;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}



PS_OUTPUT ps_flora_season(VS_OUTPUT_FLORA_SEASON In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(Diffuse2Sampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);


	if (PcfMode != PCF_NONE)
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight));
	}

	//Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

VS_OUTPUT_FLORA_SEASON_NO_SHADOW vs_flora_season_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_SEASON_NO_SHADOW, Out);
	
	
	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float timer_variable = tree_rate * time_var;
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.5) * WorldPosition.x + ((0.2*timer_variable))); //
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.76) * WorldPosition.x + ((1.1*timer_variable))); //
	
	
	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));

	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	//leaf shimmering waving - should be fastish(by altering time vra below (perhaps use the stuff from windyflora
    float2 coords = float2(tc.x,tc.y);
	coords.x = tc.x + ((0.033* (1-tc.y)) * sin(5 * (1-tc.y) + 1.75*timer_variable)); //
	coords.x = coords.x + ((0.10* (1-tc.y)) * sin(5 * (1-tc.y) + 0.25*timer_variable)); //
	
	Out.Tex0 = coords;
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora_season_no_shadow(VS_OUTPUT_FLORA_SEASON_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	
	float season = GetSeason();
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(Diffuse2Sampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}





DEFINE_TECHNIQUES(flora_season, vs_flora_season, ps_flora_season)

technique flora_season_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_season_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_season_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_season, 0, 0, 0, 0, 0)




VS_OUTPUT_FLORA_SEASON vs_flora_season_grass(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_SEASON, Out);

	
	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float timer_variable = tree_rate * time_var;
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	float texcordY = 1-tc.y;
	if ((tc.y < 0.15)||((tc.y > 0.165) && (tc.y < 0.320))||((tc.x > 0.500) && (tc.y > 0.330) && (tc.y < 0.640)))
	{
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.5) * WorldPosition.x + ((0.2*timer_variable))); //
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.76) * WorldPosition.x + ((1.1*timer_variable))); //
	//vPosition.z -= 0.1*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	}
	else //vert is a bottom vert
	{
	//vPosition.z += 0.10;
	}
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	//leaf shimmering waving - should be fastish(by altering time vra below (perhaps use the stuff from windyflora
    float2 coords = float2(tc.x,tc.y);
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//: GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;

	//   Out.Color = vColor * vMaterialColor;
	Out.Color = vColor * (vAmbientColor + vSunColor * 0.06f); //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//   Out.Color = vColor * vMaterialColor * (vAmbientColor + vSunColor * 0.15f);
	//shadow mapping variables
	Out.SunLight = (vSunColor * 0.34f)* vMaterialColor * vColor;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	Out.Color.a *= min(1.0f,(1.0f - (d / grass_detail)) * 2.0f);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}



PS_OUTPUT ps_flora_season_grass(VS_OUTPUT_FLORA_SEASON In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	float season = GetSeason();
	
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(EnvTextureSampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);


	if (PcfMode != PCF_NONE)
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight));
	}

	//Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}


VS_OUTPUT_FLORA_SEASON_NO_SHADOW vs_flora_season_grass_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_SEASON_NO_SHADOW, Out);
	
	
	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float timer_variable = tree_rate * time_var;
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3
	
	
	float texcordY = 1-tc.y;
	if ((tc.y < 0.15)||((tc.y > 0.165) && (tc.y < 0.320))||((tc.x > 0.500) && (tc.y > 0.330) && (tc.y < 0.640)))
	{
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable)); //
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.5) * WorldPosition.x + ((0.2*timer_variable))); //
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.76) * WorldPosition.x + ((1.1*timer_variable))); //
	//vPosition.z -= 0.1*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	}
	else //vert is a bottom vert
	{
	//vPosition.z += 0.10;
	}
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,vPosition);
float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 P = mul(matWorldView, vPosition); //position in view space

		//leaf shimmering waving - should be fastish(by altering time vra below (perhaps use the stuff from windyflora
    float2 coords = float2(tc.x,tc.y);
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//!: GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	Out.Color.a = min(1.0f,(1.0f - (d / grass_detail)) * 2.0f);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora_season_grass_no_shadow(VS_OUTPUT_FLORA_SEASON_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	
	float season = GetSeason();
	if (season < 0.5) //0= spring
	{
	tex_col = tex2D(MeshTextureSampler, In.Tex0);
	}
	else if ((season > 0.5)&&(season < 1.5)) //1= summer
	{
	tex_col = tex2D(EnvTextureSampler, In.Tex0);
	}
	else if ((season > 1.5)&&(season < 2.5)) //2= autumn
	{
	tex_col = tex2D(NormalTextureSampler, In.Tex0);
	}
	else if ((season > 2.5)) //3= winter
	{
	tex_col = tex2D(SpecularTextureSampler, In.Tex0);
	}
	
	//
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}


DEFINE_TECHNIQUES(flora_season_grass, vs_flora_season_grass, ps_flora_season_grass)

technique flora_season_grass_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_season_grass_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_season_grass_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_season_grass, 0, 0, 0, 0, 0)



struct VS_OUTPUT_FLORA_MAP
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float4 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float2 WorldPos		: TEXCOORD4;
};


/////////FLORA MAP SHADER
VS_OUTPUT_FLORA_MAP vs_flora_map(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_MAP, Out);

	float3 vecObjectPos = vPosition.xyz;
	float4 vecWorldPositiom = (float4)mul(matWorld,vPosition);
	//change to objspacce / vpos is in worldspace

	vPosition.z += 0.01 * sin(0.7* vPosition.y + 0.5 * time_var);
	vPosition.x += 0.015 * sin(0.9* vPosition.y + 0.4 * time_var);
	
	
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	Out.WorldPos = vWorldPos.xy;
	

	Out.Tex0.xy = tc;
	
	
	Out.Tex0.xy = tc;
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
	Out.Tex0.w = vWorldPos.x;

	
	
	
	//   Out.Color = vColor * vMaterialColor;
	Out.Color = vColor * (vAmbientColor + vSunColor * 0.06f); //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//   Out.Color = vColor * vMaterialColor * (vAmbientColor + vSunColor * 0.15f);
	//shadow mapping variables
	Out.SunLight = (vSunColor * 0.34f)* vMaterialColor * vColor;

	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


PS_OUTPUT ps_flora_map(VS_OUTPUT_FLORA_MAP In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	
	float2 TexCoord = In.Tex0.xy;
	float4 wave_amp = tex2D(SpecularTextureSampler, In.Tex0.xy);
	wave_amp.r = saturate(wave_amp.r*0.01); //0.0 to 0.
	
	
	TexCoord.x += wave_amp.r * sin(10.9* TexCoord.y + 0.7 * time_var); // NO.1= HEIGHT OF WAVE       NO.2= NUMBER OF WAVES    NO.3= SPEED OF WAVES
	
	float4 tex_col = tex2D(MeshTextureSampler, TexCoord);
	float4 tex_col_snow = tex2D(Diffuse2Sampler, TexCoord);
	float snow_amount = 1;//tex2D(NormalTextureSampler, (In.WorldPos*0.01)).a;
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	float season = GetSeason();
	float height = In.Tex0.z;
	if (season > 2.5) //3= winter
	{
	
	height *= 2;
	height -= 0.7;
	}
	else
	{
	height *=0.1;
	}
	
	snow_amount = saturate(height * (snow_amount) - 1.5f);
	tex_col = lerp(tex_col,tex_col_snow,snow_amount);
	
	
	
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	



	if (PcfMode != PCF_NONE)
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor =  tex_col * ((In.Color + In.SunLight));
	}

	//Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}



VS_OUTPUT_FLORA_NO_SHADOW vs_flora_map_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora_map_no_shadow(VS_OUTPUT_FLORA_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	
	float2 TexCoord = In.Tex0;
	float4 wave_amp = tex2D(SpecularTextureSampler, In.Tex0);
	wave_amp.r *= 0.5; //0.0 to 0.5
	wave_amp.r *= 0.1; //0.0 to 0.05
	
	TexCoord.x += wave_amp.r * sin(5.9* TexCoord.y + 0.7 * time_var); // NO.1= HEIGHT OF WAVE       NO.2= NUMBER OF WAVES    NO.3= SPEED OF WAVES
	
	float4 tex_col = tex2D(MeshTextureSampler, TexCoord);

	clip(tex_col.a - 0.05f);
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}




DEFINE_TECHNIQUES(flora_map, vs_flora_map, ps_flora_map)

technique flora_map_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_map_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_map_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_map, 0, 0, 0, 0, 0)


////END MAP FLORA



DEFINE_TECHNIQUES(flora_Instanced, vs_flora_Instanced, ps_flora)


technique grass_no_shadow
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_grass_no_shadow();
		PixelShader = compile PS_PROFILE ps_grass_no_shadow();
	}
}

DEFINE_TECHNIQUES(grass, vs_grass, ps_grass)

technique grass_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_grass_no_shadow();
		PixelShader = compile PS_PROFILE ps_grass_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(grass, 0, 0, 0, 0, 0)
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef MAP_SHADERS

// How much to scale the relief shading that is already in this vertex's colour, so that it
// becomes the shading for the hour it is now.
//
// populateMap works out max(N . L, 0) squared for every vertex of the world map and multiplies
// it into the colour, once, from wherever the sun stood when the map was built - and the map
// is built once per process. So the shadows in the shadow map follow the clock, and the fine
// detail the normal map adds in the pixel shader follows it too, while the large form of the
// relief is lit from the same side at midnight as at noon. On the flat that goes unnoticed -
// the median face of Calradia leans five degrees and the square of a cosine near one hardly
// moves - but a mountainside stays bright with the sun behind it.
//
// A ratio, not a replacement, and that is what keeps this cheap in every sense. The baked
// value does not sit alone in that colour: the ground's noise is in there, the darkening
// towards the sea, the river's green, and the snow layer's flat white which is written OVER
// the shading rather than under it. Dividing the baked term out and multiplying the live one
// in reproduces albedo * shading(now) exactly, for every one of those, and asks the engine to
// change nothing about the bake - so a module with its own effect goes on seeing the colours
// it always saw, and an older engine beside a newer effect sends nought in w and gets them
// too.
//
// The division is safe by construction: the engine's expression has a floor of 0.1 under it,
// so the denominator cannot approach zero, and the quotient is bounded by ten.
//
// The one place this shows where vanilla shaded nothing is the snow layer, whose colour is
// replaced by a flat 0.9 after the multiply and therefore carries no baked term to undo. The
// ratio lands on it as shading it never had. Snowy ground is nearly level, so it sits within
// a fifth of one over the day; a steep snowy face can go brighter, and the saturate() every
// one of these vertex shaders already ends with is what catches that.
float get_map_relief_shading(float3 vWorldN)
{

	float2 n_dot_l = saturate(float2(dot(vWorldN, -vWse2MapRelief[0].xyz),
									 dot(vWorldN, -vWse2MapRelief[1].xyz)));
	// The engine's own expression, twice over: min(lightAmount * 1.3 + 0.1, 1).
	float2 shading = min(n_dot_l * n_dot_l * 1.3f + 0.1f, 1.0f);

	return lerp(1.0f, shading.x / shading.y, vWse2MapRelief[0].w);
}



struct VS_OUTPUT_NEW_MAP
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float4 Tex0					: TEXCOORD0;
	float3 CameraDir				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	float3 SunLightDir			: TEXCOORD4;
	float3 SkyLightDir			: TEXCOORD5;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_NEW_MAP vs_new_map(uniform const int PcfMode, float4 vPosition : POSITION, 
									float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
									float2 tc : TEXCOORD0, float4 vColor : COLOR0,float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_NEW_MAP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	Out.Tex0.xy = tc;
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
	Out.Tex0.w = vWorldPos.x;

	float4 diffuse_light = vAmbientColor;

	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The sun term of this technique carries no vertex colour, so the colour is the only
	// product the bake reaches here.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

	//shadow mapping variables

	//move sun light to pixel shader
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLightDir = normalize(mul(TBNMatrix, -vSunDir));
	
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.CameraDir = mul(TBNMatrix, -Out.ViewDir.xyz);
	
	Out.WorldNormal = vWorldN;
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


PS_OUTPUT ps_new_map(VS_OUTPUT_NEW_MAP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	
	
		
	float2 parallaxcoords = 0.95*In.Tex0.xy;
	parallaxcoords.x = parallaxcoords.x + 0.1*sin(parallaxcoords.y);
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 1.0);//0.04;
     float bias = (factor * -0.5f);//-0.02; 

	//PARALLAX TEX A
	float height = tex2D(EnvTextureSampler, parallaxcoords).a;
	float offset = height * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.xy += offset * viewVec.xy;
	//In.PosWater.xy += offset * viewVec.xy;
	parallaxcoords +=offset * viewVec.xy;
	}
//PARALLAX END

	
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float season = GetSeason();
	float height = In.Tex0.z;
	if (season > 2.5) //3= winter
	{
	
	height *= 2;
	height += 1.65;
	}
	else
	{
	height *=1;
	}
	
	tex_col.rgb += saturate(height * (tex_col.a) - 1.5f);
	tex_col.a = 1.0f;
	
	//parallax darkening
	tex_col.rgb = lerp(tex_col.rgb*float3(0.8,0.75,0.65), tex_col.rgb*1.30,1-tex2D(EnvTextureSampler, parallaxcoords).a);
	//
	
	
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy * map_normal_detail_factor).rgb - 1.0f);
	float3 normalpara = (2.0f * tex2D(EnvTextureSampler, parallaxcoords).rgb - 1.0f);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	float4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor * vMaterialColor;// * vColor;  vertex color needed??
	
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	

	
	Output.RGBColor =  tex_col * ((In.Color + In_SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalpara)));
		float fresnel2 = 1-(saturate(dot( normalize(In.ViewDir), normal)));
		
		fresnel *= fresnel2; 
		//fresnel = max(0.75,fresnel);
		//fresnel = min(0.3,fresnel);
		Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*fresnel,0.5);//max(0.6,fresnel+0.1); 
	}	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VertexShader vs_new_map_compiled_PCF_NONE = compile VS_PROFILE vs_new_map(PCF_NONE);
VertexShader vs_new_map_compiled_PCF_DEFAULT = compile VS_PROFILE vs_new_map(PCF_DEFAULT);
VertexShader vs_new_map_compiled_PCF_NVIDIA = compile VS_PROFILE vs_new_map(PCF_NVIDIA);

technique new_map_shader
{
	pass P0
	{
		VertexShader = vs_new_map_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_new_map(PCF_NONE);
	}
}


PS_OUTPUT ps_new_map_2(VS_OUTPUT_NEW_MAP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	
	
		
	float2 parallaxcoords = 0.95*In.Tex0.xy;
	parallaxcoords.x = parallaxcoords.x + 0.1*sin(parallaxcoords.y);
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 1.0);//0.04;
     float bias = (factor * -0.5f);//-0.02; 

	//PARALLAX TEX A
	float height = tex2D(EnvTextureSampler, parallaxcoords).a;
	float offset = height * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.xy += offset * viewVec.xy;
	//In.PosWater.xy += offset * viewVec.xy;
	parallaxcoords +=offset * viewVec.xy;
	}
//PARALLAX END

	
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float season = GetSeason();
	float height = In.Tex0.z;
	float latitude = In.Tex0.w + 155; //(so oriin is in mid north sea)
	if (season > 2.5) //3= winter
	{
	height *= 2;
	height += 1;
	height *= 1.5;
	}
	else
	{
	height *= 2;
	height += 1;
	latitude = 1-saturate(latitude);
	latitude += 0.5;
	height *= latitude;
	}
	
	tex_col.rgb += saturate(height * (tex_col.a) - 1.5f);
	tex_col.a = 1.0f;
	
	//parallax darkening
	tex_col.rgb = lerp(tex_col.rgb*float3(0.8,0.75,0.65), tex_col.rgb*1.30,1-tex2D(EnvTextureSampler, parallaxcoords).a);
	//
	
	
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy * map_normal_detail_factor).rgb - 1.0f);
	float3 normalpara = (2.0f * tex2D(EnvTextureSampler, parallaxcoords).rgb - 1.0f);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	float4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor * vMaterialColor;// * vColor;  vertex color needed??
	
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	

	
	Output.RGBColor =  tex_col * ((In.Color + In_SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalpara)));
		float fresnel2 = 1-(saturate(dot( normalize(In.ViewDir), normal)));
		
		fresnel *= fresnel2; 
		//fresnel = max(0.75,fresnel);
		//fresnel = min(0.3,fresnel);
		Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*fresnel,0.5);//max(0.6,fresnel+0.1); 
	}	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



technique new_map_shader_snow
{
	pass P0
	{
		VertexShader = vs_new_map_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_new_map_2(PCF_NONE);
	}
}






//---
struct VS_OUTPUT_MAP
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_MAP vs_main_map(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, 
							float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space


	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;

	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	// Both products, because vColor carries the baked shading into both of them in this
	// technique. Only rgb: the alpha of the vertex colour is how the map's layers blend
	// over one another, and the bake never touched it either.
	float map_relief = get_map_relief_shading(vWorldN);

	Out.Color.rgb *= map_relief;
	Out.SunLight.rgb *= map_relief;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.WorldNormal = vWorldN;
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_map(VS_OUTPUT_MAP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalize(In.WorldNormal))));
		fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6,fresnel+0.1); 
	}	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(diffuse_map, vs_main_map, ps_main_map)	//diffuse shader with fresnel effect

//---
struct VS_OUTPUT_MAP_BUMP
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	//float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	float3 SunLightDir			: TEXCOORD4;
	float3 SkyLightDir			: TEXCOORD5;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_MAP_BUMP vs_main_map_bump(uniform const int PcfMode, float4 vPosition : POSITION, 
									float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
									float2 tc : TEXCOORD0, float4 vColor : COLOR0,float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;

	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The sun term of this technique carries no vertex colour, so the colour is the only
	// product the bake reaches here.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

	//shadow mapping variables

	//move sun light to pixel shader
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLightDir = normalize(mul(TBNMatrix, -vSunDir));
	
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.WorldNormal = vWorldN;
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_map_bump(VS_OUTPUT_MAP_BUMP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * map_normal_detail_factor).rgb - 1.0f);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	float4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor * vMaterialColor;// * vColor;  vertex color needed??
	
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In_SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalize(In.WorldNormal))));
		fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6,fresnel+0.1); 
	}	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(diffuse_map_bump, vs_main_map_bump, ps_main_map_bump)	//diffuse shader with fresnel effect + bumpmapping(if shader_quality medium)..


struct VS_OUTPUT_MAP_BUMP_BEACH
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float2 VertPos				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	float3 SunLightDir			: TEXCOORD4;
	float3 SkyLightDir			: TEXCOORD5;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_MAP_BUMP_BEACH vs_main_map_bump_beach(uniform const int PcfMode, float4 vPosition : POSITION, 
									float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
									float2 tc : TEXCOORD0, float4 vColor : COLOR0,float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_BUMP_BEACH, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	
	Out.VertPos.x = vPosition.z;
	Out.VertPos.y = -30.02 + 0.03 * sin(35.8*  vPosition.x + 2.5 * time_var); // 3 is approximate level of water, and equation after is water including waves

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;

	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//point lights
	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The sun term of this technique carries no vertex colour, so the colour is the only
	// product the bake reaches here.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

	//shadow mapping variables

	//move sun light to pixel shader
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLightDir = normalize(mul(TBNMatrix, -vSunDir));
	
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.WorldNormal = vWorldN;
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_map_bump_beach(VS_OUTPUT_MAP_BUMP_BEACH In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * map_normal_detail_factor).rgb - 1.0f);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	float4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor * vMaterialColor;// * vColor;  vertex color needed??
	
	float sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In_SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalize(In.WorldNormal))));
		fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6,fresnel+0.1); 
	}	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	
	if (In.VertPos.x < In.VertPos.y) //if pixel is below height of 
	{
	float2 TexSiz = In.Tex0 ;
	TexSiz.x += (time_var * 0.1);	
	Output.RGBColor.rgb += (0.5 * tex2D(Diffuse2Sampler, TexSiz));// saturate(0.0 + (In.ViewDir.w/2));
	TexSiz.x = In.Tex0.x - (time_var * 0.1);	
	Output.RGBColor.rgb += (0.5* tex2D(Diffuse2Sampler, TexSiz));// saturate(0.0 + (In.ViewDir.w/2));
	//Output.RGBColor.rgb *= 0.6;
	Output.RGBColor.rgb *= saturate(0.08*(In.VertPos.x));
	}
	
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(diffuse_map_bump_beach, vs_main_map_bump_beach, ps_main_map_bump_beach)	//diffuse shader with fresnel effect + bumpmapping(if shader_quality medium)..



//---
struct VS_OUTPUT_MAP_MOUNTAIN
{
	float4 Pos					: POSITION;
	float  Fog				    : FOG;
	
	float4 Color				: COLOR0;
	float3 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};

VS_OUTPUT_MAP_MOUNTAIN vs_map_mountain(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, 
										float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_MOUNTAIN, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0.xy = tc;
	Out.Tex0.z = /*saturate*/(0.7f * (vWorldPos.z - 1.5f));

	float4 diffuse_light = vAmbientColor;
	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The sun term of this technique carries no vertex colour, so the colour is the only
	// product the bake reaches here.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.WorldNormal = vWorldN;
	
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_map_mountain(VS_OUTPUT_MAP_MOUNTAIN In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	tex_col.rgb += saturate(In.Tex0.z * (tex_col.a) - 1.5f);
	tex_col.a = 1.0f;
	
	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor =  saturate(tex_col) * ((In.Color + In.SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor = saturate(tex_col) * (In.Color + In.SunLight);
	}
	
	{
		float fresnel = 1-(saturate(dot( In.ViewDir, In.WorldNormal)));
	//	fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6,fresnel+0.1); 
	}	
	
	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(map_mountain, vs_map_mountain, ps_map_mountain)


//---
struct VS_OUTPUT_MAP_MOUNTAIN_BUMP
{
	float4 Pos					: POSITION;
	float4 Color					: COLOR0;
	float3 Tex0					: TEXCOORD0;
	//float4 SunLight				: TEXCOORD1;
	float4 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	float3 SunLightDir			: TEXCOORD4;
	float3 SkyLightDir			: TEXCOORD5;
	
	float3 ViewDir				: TEXCOORD6;
	float3 WorldNormal			: TEXCOORD7;
};
VS_OUTPUT_MAP_MOUNTAIN_BUMP vs_map_mountain_bump(uniform const int PcfMode, float4 vPosition : POSITION, 
												float3 vNormal : NORMAL,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
												float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_MOUNTAIN_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0.xy = tc;
	Out.Tex0.z = /*saturate*/(0.7f * (vWorldPos.z - 1.5f));

	float4 diffuse_light = vAmbientColor;
	if (true /*_UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The sun term of this technique carries no vertex colour, so the colour is the only
	// product the bake reaches here.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

	//shadow mapping variables
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor;
	Out.SunLightDir = normalize(mul(TBNMatrix, -vSunDir));
			
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	
	Out.ViewDir = normalize(vCameraPos-vWorldPos);
	Out.WorldNormal = vWorldN;
	
	
	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_map_mountain_bump(VS_OUTPUT_MAP_MOUNTAIN_BUMP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	float4 sample_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	
	INPUT_TEX_GAMMA(sample_col.rgb);
	float4 tex_col = sample_col;
	
	tex_col.rgb += saturate(In.Tex0.z * (sample_col.a) - 1.5f);
	tex_col.a = 1.0f;
	/*    
	float snow = In.Tex0.z * (0.1f + sample_col.a) - 1.5f;
	if (snow > 0.5f)
	{
		tex_col = float4(1.0f,1.0f,1.0f,1.0f);
	}
*/    

	
	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * map_normal_detail_factor).rgb - 1.0f);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor;
	float4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor;
	

	if ((PcfMode != PCF_NONE))
	{
		float sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor =  saturate(tex_col) * ((In.Color + In_SunLight * sun_amount));
	}
	else
	{
		Output.RGBColor = saturate(tex_col) * (In.Color + In_SunLight);
	}
	
	{
		float fresnel = 1-(saturate(dot( In.ViewDir, In.WorldNormal)));
	//	fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6,fresnel+0.1); 
	}	
	
	
	// gamma correct
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

DEFINE_TECHNIQUES(map_mountain_bump, vs_map_mountain_bump, ps_map_mountain_bump)

//---
struct VS_OUTPUT_MAP_WATER
{
	float4 Pos           : POSITION;
	float4 Color	     : COLOR0;
	float2 Tex0          : TEXCOORD0;
	float3 LightDir		 : TEXCOORD1;//light direction for bump
	float3 CameraDir	 : TEXCOORD3;//camera direction for bump
	float4 PosWater		 : TEXCOORD4;//position according to the water camera
	float  Fog           : FOG;
};
VS_OUTPUT_MAP_WATER vs_map_water (uniform const bool reflections, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_WATER, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc + texture_offset.xy;


	float4 diffuse_light = vAmbientColor + vLightColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	diffuse_light += (wNdotSun) * vSunColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor) * diffuse_light;
	
	
	if(reflections)
	{
		float4 water_pos = mul(matWaterViewProj, vWorldPos);
		Out.PosWater.xy = (float2(water_pos.x, -water_pos.y)+water_pos.w)/2;
		Out.PosWater.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * water_pos.w);
		Out.PosWater.zw = water_pos.zw;
	}
	
	{
		float3 vWorldN = float3(0,0,1); //vNormal; //normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
		float3 vWorld_tangent  = float3(1,0,0); //normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
		float3 vWorld_binormal = float3(0,1,0); //normalize(cross(vWorld_tangent, vNormal)); //normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space

		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		float3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.CameraDir = mul(TBNMatrix, -point_to_camera_normal);
		Out.LightDir = mul(TBNMatrix, -vSunDir);
	}


	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




PS_OUTPUT ps_map_water(uniform const bool reflections, VS_OUTPUT_MAP_WATER In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;

	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	/////////////////////
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * 8).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	
	float NdotL = saturate( dot(normal, In.LightDir) );
	float3 vView = normalize(In.CameraDir);

	// Fresnel term
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);
	Output.RGBColor.rgb += fresnel * In.Color.rgb;
	/////////////////////
		
	if(reflections)
	{
		//float4 tex = tex2D(ReflectionTextureSampler, g_HalfPixel_ViewportSizeInv.xy + 0.25f * normal.xy + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
		In.PosWater.xy += 0.35f * normal.xy;
		float4 tex = tex2Dproj(ReflectionTextureSampler, In.PosWater);
		INPUT_OUTPUT_GAMMA(tex.rgb);
		tex.rgb = min(tex.rgb, 4.0f);
		
		Output.RGBColor.rgb *= NdotL * lerp(tex_col.rgb, tex.rgb, reflection_factor);
	}
	else 
	{
		Output.RGBColor.rgb *= tex_col.rgb;
	}

	OUTPUT_GAMMA(Output.RGBColor.rgb);	//0.5 * normal + 0.5; //
	//Output.RGBColor.rgb = In.Color.rgb;
	
	Output.RGBColor.a = In.Color.a * tex_col.a;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}







//////
VS_OUTPUT_MAP_WATER vs_map_foam (uniform const bool reflections, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_WATER, Out);

	float2 Amplitude = float2(0.2,1);
	float2 Period = float2(20,10);
	
	float2 WorldPosition = float2(tc.x,tc.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	
	
	
	if (vPosition.z < 0.7)
	{
	vPosition.z = vPosition.z + Amplitude.x * sin(Period.x *  WorldPosition.x + time_var); //
	vPosition.z = vPosition.z + Amplitude.y * sin(Period.y *  WorldPosition.y + time_var); //
	}
		
	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;


	float4 diffuse_light = vAmbientColor + vLightColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	diffuse_light += (wNdotSun) * vSunColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor) * diffuse_light;
	
	Out.PosWater = vWorldPos;
	
	
	{
		float3 vWorldN = float3(0,0,1); //vNormal; //normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
		float3 vWorld_tangent  = float3(1,0,0); //normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
		float3 vWorld_binormal = float3(0,1,0); //normalize(cross(vWorld_tangent, vNormal)); //normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space

		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		float3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.CameraDir = mul(TBNMatrix, -point_to_camera_normal);
		Out.LightDir = mul(TBNMatrix, -vSunDir);
	}


	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




PS_OUTPUT ps_map_foam(uniform const bool reflections, VS_OUTPUT_MAP_WATER In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;

	
			
	float3 WorldPosition = In.PosWater.xyz;
	if ((WorldPosition.x < -125))
	{
	In.Tex0 *=0.75;
	In.Tex0 = rotatevector(In.Tex0.xy,225);
	In.Tex0.y -= (0.05*time_var);
	}
	
	else if ((WorldPosition.y > 273) && (WorldPosition.x < -75))
	{
	In.Tex0 *=0.75;
	In.Tex0 = 1-In.Tex0;
	In.Tex0.y -= (0.05*time_var);
	}
	else if ((WorldPosition.y > 213) && (WorldPosition.x > -75))
	{
	In.Tex0 *=0.75;
	In.Tex0.y -= (0.05*time_var);
	}
	else if ((WorldPosition.x > -125) && (WorldPosition.x < -50))
	{
	In.Tex0 *=0.75;
	In.Tex0 = rotatevector(In.Tex0.xy,90);
	In.Tex0.y -= (0.05*time_var);
	}
	else if ((WorldPosition.y < 213) && (WorldPosition.x > -50))
	{
	In.Tex0 *=0.75;
	In.Tex0 = rotatevector(In.Tex0.xy,270);
	In.Tex0.y -= (0.05*time_var);
	}
	else
	{
	In.Tex0.y -= (0.05*time_var);
	}
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	/////////////////////
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * 8).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	
	float NdotL = saturate( dot(normal, In.LightDir) );
	float3 vView = normalize(In.CameraDir);

	// Fresnel term
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);
	Output.RGBColor.rgb += fresnel * In.Color.rgb;
	/////////////////////


	Output.RGBColor.rgb *= tex_col.rgb;

    Output.RGBColor.rgb *= 0.8;
	OUTPUT_GAMMA(Output.RGBColor.rgb);	//0.5 * normal + 0.5; //
	//Output.RGBColor.rgb = In.Color.rgb;
	
	Output.RGBColor.a = In.Color.a * tex_col.a;
	
	/*
	if ((WorldPosition.x < -146) && (WorldPosition.x > -255) && (WorldPosition.y < 235) && (WorldPosition.y > 188))
		{
	Output.RGBColor.rgb = float3(1.8,0.2,0.2);
		}
	else if (WorldPosition.x > -146)
	{
	Output.RGBColor.rgb = float3(0.2,1.8,0.2);
	}
	*/
	
	
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique map_water
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_map_water(false);
		PixelShader = compile PS_PROFILE ps_map_water(false);
	}
}
technique map_water_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_map_water(true);
		PixelShader = compile PS_PROFILE ps_map_water(true);
	}
}

technique map_foam
{
	pass P0
	{
		VertexShader = compile vs_3_0 vs_map_foam(true);
		PixelShader = compile ps_3_0 ps_map_foam(true);
	}
}


//LAGRANDMASTERS NEW MAP WATER SHADERS
struct VS_OUTPUT_MAP_WATER_NEWb
{
	float4 Pos          : POSITION;
	float2 Tex0         : TEXCOORD0;
	float4 LightDir_Alpha	: TEXCOORD1;//light direction for bump
	float4 LightDif		: TEXCOORD2;//light diffuse for bump
	float4 CameraDir	: TEXCOORD3;//camera direction for bump
	float4 PosWater		: TEXCOORD4;//position according to the water camera
	float  Fog          : FOG;
	
	float4 projCoord 	: TEXCOORD5;
	float  Depth    	: TEXCOORD6; 
	float3 WaveDiff		: TEXCOORD7;
};
/////////////////////////////


struct VS_OUTPUT_MAP_WATER_NEW
{
	float4 Pos           : POSITION;
	float4 Color	     : COLOR0;
	float2 Tex0          : TEXCOORD0;
	//float3 LightDir		 : TEXCOORD1;//light direction for bump
	float3 CameraDir	 : TEXCOORD3;//camera direction for bump
	float4 PosWater		 : TEXCOORD4;//position according to the water camera
	float  Fog           : FOG;
	
	float4 projCoord 	: TEXCOORD5;
	float2  Depth    	: TEXCOORD6; 
	
	float4 LightDir_Alpha	: TEXCOORD1;//light direction for bump
	float4 LightDif		: TEXCOORD2;//light diffuse for bump
	
};



	
VS_OUTPUT_MAP_WATER_NEW vs_map_water_new (uniform const bool reflections, float4 vPosition : POSITION, float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_WATER_NEW, Out);

	float4 vWorldPosNoMove = (float4)mul(matWorld,vPosition);
	
	
	float2 Amplitude = float2(0.07,0.08);
	float2 Period = float2(20,13);
	float2 WorldPosition = float2(tc.x,tc.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	
	if (vPosition.z < 0.7)
	{
	vPosition.z = vPosition.z + Amplitude.x * sin(Period.x *  WorldPosition.x + time_var); //
	vPosition.z = vPosition.z + Amplitude.y * sin(Period.y *  WorldPosition.y + time_var); //
	 }
	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	//parallax
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	
	//float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = 0.065*float2(vWorldPos.x,vWorldPos.y);
    Out.Tex0.y *= 0.75;

	float4 diffuse_light = vAmbientColor + vLightColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	diffuse_light += (wNdotSun) * vSunColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor) * diffuse_light;
	Out.Color.w = vWorldPosNoMove.z;
	
	//if(reflections)
	{
		float4 water_pos = mul(matWaterViewProj, vWorldPos);
		Out.PosWater.xy = (float2(water_pos.x, -water_pos.y)+water_pos.w)/2;
		Out.PosWater.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * water_pos.w);
		Out.PosWater.zw = water_pos.zw;
	}
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);
	{

	
		float3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);
	//	Out.LightDir = mul(TBNMatrix, -vSunDir);
	}

	    Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
		Out.Depth.x = Out.Pos.z * far_clip_Inv;
		
		
	Out.LightDif = 0; //vAmbientColor;
	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor * vColor;
	totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;
		
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	Out.Depth.y = length(view_vec);
		
		

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




	






PS_OUTPUT ps_map_water_new(uniform const bool reflections, VS_OUTPUT_MAP_WATER_NEW In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  0.25*In.Color;

	In.Tex0 *= 1.5;
	
	float time_variable = 0.2*time_var;//Timer;//
	float2 TexOffsetA =In.Tex0;
	float2 TexOffsetB =In.Tex0;
	
	
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 1.4);//0.04;
     float bias = (factor * -0.7f);//-0.02; 

	//PARALLAX TEX A
	TexOffsetA = float2(In.Tex0.x + (0.25*time_variable),In.Tex0.y );
	float height = tex2D(Diffuse2Sampler, TexOffsetA).a;
	//height *= sin(0.5*time_var + 10*In.Tex0.x);
	float offset = height * volume + bias;
	
	//PARALLAX TEX B
	TexOffsetB = float2(In.Tex0.x,In.Tex0.y + (0.15*time_variable));
	float heightB = tex2D(Diffuse2Sampler, TexOffsetB).a;
	//height *= sin(0.5*time_var + 10*In.Tex0.x);
	float offsetB = heightB * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0 += offset * (viewVec.xy);
	In.Tex0 += offsetB * (viewVec.xy);
	}
//PARALLAX END
	

//NORMAL CALCULATED (USING PARALLAXED TEX COORDS)
	float3 normal;
	float3 normal2;
   //Normalmap A
		TexOffsetA = float2(In.Tex0.x + (0.25*time_variable),In.Tex0.y );
		normal.xy = (2.0f * tex2D(NormalTextureSampler, TexOffsetA).ag - 1.0f);
		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
		
		
		TexOffsetB = float2(In.Tex0.x,In.Tex0.y + (0.15*time_variable));
		normal2.xy = (2.0f * tex2D(NormalTextureSampler, TexOffsetB).ag - 1.0f);
		normal2.z = sqrt(1.0f - dot(normal2.xy, normal2.xy));
		
	normal = lerp(normal,normal2,0.5);
//END NORMAL CALCULATIONS	
	
	
	float dist = In.Depth.y;
	dist = saturate(dist*0.0075);
    
//Lihting	
	float NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));

	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	
	float3 vView = normalize(In.CameraDir);
	float2 reflectcoords = (0.25f * normal.xy) + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w));
	float4	tex = tex2D(ReflectionTextureSampler,reflectcoords);
	INPUT_OUTPUT_GAMMA(tex.rgb);

	
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);
	float3 RefColor = saturate((tex.rgb * fresnel));
		
	float coastheight = saturate((In.Color.w - 0.361)*2);
    float3 coastproximity = saturate(min(pow(coastheight+0.23,2.3),coastheight));
    //RefColor *= saturate(0.8-coastproximity);
	
	Output.RGBColor.a = 1.0f - 0.3f * In.CameraDir.z;
	float vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
	
//Diffuse Colouring
	float3 cWaterColor = 5*float3(1.0f/255.0f, 5.0f/255.0f, 10.0f/255.0f);
	
	float3 WaterColorLightDark = lerp(cWaterColor*0.5,cWaterColor*1.2, 1-(tex2D(Diffuse2Sampler, TexOffsetA).a));//saturate(dot(vView, normal)));
	cWaterColor = lerp(WaterColorLightDark,cWaterColor,dist);//make ligth dark only when close
	
	float fresnel2 = 1-saturate(dot(In.CameraDir, normal));
	fresnel2 *= max(0.25,In.Color);
	cWaterColor = cWaterColor * fresnel2;

	
   float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	float3 DifColor = cWaterColor;//(2*cWaterColor) * fresnel;
	
//IMPLEMENTING COLOURING AND LIGHTING (more reflections when zoomed out)
	

	if (In.CameraDir.z > 0.5)
	{
	Output.RGBColor.rgb += lerp((DifColor+RefColor),(12.0*DifColor+5.0*RefColor),In.CameraDir.z -0.5);
   }
   else
   {
   Output.RGBColor.rgb += (DifColor+RefColor);
   }
   

	//implement foam coords
    float2 FoamOffset = float2(2*In.Tex0.x,2*In.Tex0.y - (0.1*time_variable));


	
//OCEAN FLOOR PARALLAX SECTION
	float2 oceanfloorcord = In.Tex0;
	float3 viewVecOceanFloor = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 20.0);//0.04;
     float bias = (factor * -10.0);//-0.02; 

	//PARALLAX TEX A
	float height = 1-(0.5*coastheight);//tex2D(Diffuse2Sampler, TexOffsetA).a;
	float offset = height * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.y *= 1.333;
	oceanfloorcord = In.Tex0 - offset * viewVecOceanFloor.xy;
	oceanfloorcord *=2;
	
		if (coastheight > 0.08)
		{
			float3 oceanfloorstrong = 0.5*(coastheight-0.08)*(tex2D(SpecularTextureSampler,oceanfloorcord).rgb);
			float3 oceanfloorweak = 0.17*(coastheight-0.08)*(tex2D(SpecularTextureSampler,oceanfloorcord).rgb);
			oceanfloorstrong*= max(0.25,In.Color);
			oceanfloorweak*= max(0.25,In.Color);

			Output.RGBColor.rgb = lerp(Output.RGBColor.rgb +oceanfloorstrong,Output.RGBColor.rgb +oceanfloorweak,saturate(dist*1.8));//min(dist,0.85));
		
		//caustics
		float3 caustics = 0.5*saturate((coastheight-0.08)*(float3(0.0,0.0,0.0) +(tex2D(SpecularTextureSampler,(0.4*oceanfloorcord)+0.075*time_var).a)));
		caustics += 0.5*saturate((coastheight-0.08)*(float3(0.0,0.0,0.0) +(tex2D(SpecularTextureSampler,float2((0.4*oceanfloorcord.x)-0.08*time_var,(0.4*oceanfloorcord.x)-0.089*time_var)).a)));
		caustics *=0.5;
		caustics *= float3 (0.2,0.2,1.0);
		caustics*= max(0.25,In.Color);
		Output.RGBColor.rgb = lerp(Output.RGBColor.rgb+0.95*caustics,Output.RGBColor.rgb+0.25*caustics,saturate(dist*1.5));//min(dist,0.85));
		
		//foam
		float3 FoamColor = saturate(float3(0,0,0)+0.4*((coastheight-0.08)* pow(tex2D(MeshTextureSampler, FoamOffset).a,2)));
		FoamColor*= max(0.25,In.Color);
		Output.RGBColor.rgb = lerp(Output.RGBColor.rgb+0.95*FoamColor,Output.RGBColor.rgb+0.10*FoamColor,saturate(dist*2));//min(dist,0.85));
		
		
		}
	}

	Output.RGBColor.a = 1;			
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = saturate(Output.RGBColor.a);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



VS_OUTPUT_MAP_WATER_NEW vs_map_water_river_new (uniform const bool reflections, float4 vPosition : POSITION, float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_WATER_NEW, Out);

	
	float2 Amplitude = float2(0.2,1);
	float2 Period = float2(20,10);
	float2 WorldPosition = float2(tc.x,tc.y);//float2((matWorldViewProj,vPosition.x),(matWorldViewProj,vPosition.y));
	
	if (vPosition.z < 0.95)
	{
	vPosition.z = vPosition.z + Amplitude.x * sin(Period.x *  WorldPosition.x + time_var); //
	}
	vPosition.z = vPosition.z -5.5;
	 
	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	//parallax
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	
	//float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = 0.065*float2(vWorldPos.x,vWorldPos.y);
    Out.Tex0.y *= 0.75;

	float4 diffuse_light = vAmbientColor + vLightColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	float wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	diffuse_light += (wNdotSun) * vSunColor;

	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor) * diffuse_light;
	
	
	//if(reflections)
	{
		float4 water_pos = mul(matWaterViewProj, vWorldPos);
		Out.PosWater.xy = (float2(water_pos.x, -water_pos.y)+water_pos.w)/2;
		Out.PosWater.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * water_pos.w);
		Out.PosWater.zw = water_pos.zw;
	}
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);
	{


		float3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.CameraDir = mul(TBNMatrix, -point_to_camera_normal);
	//	Out.LightDir = mul(TBNMatrix, -vSunDir);
	}

	    Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
		Out.Depth.x = Out.Pos.z * far_clip_Inv;
		
		
	Out.LightDif = 0; //vAmbientColor;
	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor * vColor;
	totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;
		
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	Out.Depth.y = length(view_vec);
		
		

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}




PS_OUTPUT ps_map_water_river_new(uniform const bool reflections, VS_OUTPUT_MAP_WATER_NEW In) 
{ 
	PS_OUTPUT Output;
	In.Color *= 0.5;
	Output.RGBColor =  0.25*In.Color;

	
	float time_variable = 0.2*time_var;//Timer;//
	float2 TexOffsetA =In.Tex0;
	float2 TexOffsetB =In.Tex0;
	
	
	
//PARALLAX SECTION
	float3 viewVec = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 1.0);//0.04;
     float bias = (factor * -0.5f);//-0.02; 

	//PARALLAX TEX A
	TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
	float height = tex2D(Diffuse2Sampler, TexOffsetA).a;
	//height *= sin(0.5*time_var + 10*In.Tex0.x);
	float offset = height * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0 += offset * viewVec.xy;
	//In.PosWater.xy += offset * viewVec.xy;
	}
//PARALLAX END
	

//NORMAL CALCULATED (USING PARALLAXED TEX COORDS)
	float3 normal;
	float3 normal2;
   //Normalmap A
		TexOffsetA = float2(In.Tex0.x,In.Tex0.y + (0.1*time_variable));
		normal.xy = (2.0f * tex2D(NormalTextureSampler, TexOffsetA).ag - 1.0f);
		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
//END NORMAL CALCULATIONS	
	
	
	
//Lihting	
	float NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));

	//float NdotL = saturate( dot(normal, In.LightDir) );
	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	
	float3 vView = normalize(In.CameraDir);
	float2 reflectcoords = (0.25f * normal.xy) + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w));
	float4	tex = tex2D(ReflectionTextureSampler,reflectcoords);
	INPUT_OUTPUT_GAMMA(tex.rgb);

	
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);
	float3 RefColor = saturate((0.5*(tex.rgb * fresnel)));
		
    float3 coastproximity = saturate(min(pow(In.Color+0.23,2.3),In.Color));
    RefColor *= saturate(0.8-coastproximity);
	
	Output.RGBColor.a = 1.0f - 0.3f * In.CameraDir.z;
	float vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
	
//Diffuse Colouring
	const float3 g_cDownWaterColor = lerp(float3(4.5f/255.0f, 8.0f/255.0f, 6.0f/255.0f),float3(1.0f/255.0f, 4.0f/255.0f, 6.0f/255.0f),(1-In.Color));
	const float3 g_cUpWaterColor   = lerp(float3(5.0f/255.0f, 7.0f/255.0f, 7.0f/255.0f),float3(1.0f/255.0f, 5.0f/255.0f, 10.0f/255.0f),(1-In.Color));
	float3 cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor, 1- (tex2D(Diffuse2Sampler, TexOffsetA).a));//saturate(dot(vView, normal)));

	float dist = In.Depth.y;
	dist = saturate(dist*0.0075);
	cWaterColor = lerp(cWaterColor, g_cUpWaterColor, dist);//saturate(dot(vView, normal)));
	
	
	
   float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	cWaterColor *= 3;
	fog_fresnel_factor *= fog_fresnel_factor;
	fog_fresnel_factor *= fog_fresnel_factor;
	float3 DifColor = cWaterColor * saturate(0.5*fog_fresnel_factor);
	DifColor = (2*cWaterColor) * fresnel;
	
//IMPLEMENTING COLOURING AND LIGHTING (less reflections when zoomed out)
	//float dist = In.Depth.y;
	//dist = saturate(dist*0.0075);
    Output.RGBColor.rgb += lerp((DifColor+0.65*RefColor),(DifColor+0.45*RefColor),dist);
   
   
   
   //implement foam
    float2 FoamTexCo = float2((In.Tex0.x + 0.10*sin(2*In.Tex0.y)),(In.Tex0.y+ 0.10*sin(2.4*In.Tex0.y)));
	float2 FoamOffset = float2(In.Tex0.x,In.Tex0.y - (0.1*time_variable));
	float foam = tex2D(MeshTextureSampler, FoamOffset).a;
	float3 FoamColor = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb+foam,saturate(pow(In.Color+0.25,2))); //lerp so more foam near coasts (In.Color)
	Output.RGBColor.rgb = lerp(FoamColor,Output.RGBColor.rgb,min(dist,0.85));//lerp so more foam less visible when far zoomed out
	//
/////
	

	
	
////


	//PERHAPS SINE THE TEX COORDS SO THAT THEY ARE NOT SO REPETITIVE
	//NEXT MOVE ON TO DENMARK?UK? THEN LASTLY USE THORGGRIMS TO SCULPT BEACHES ECT
	
	
//OCEAN FLOOR PARALLAX SECTION
	float2 oceanfloorcord = In.Tex0;
	float3 viewVecOceanFloor = normalize(In.CameraDir);
	{
     float factor = (0.01f * vSpecularColor.x);
     float volume = (factor * 15.0);//0.04;
     float bias = (factor * -12.5f);//-0.02; 

	//PARALLAX TEX A
	float height = 1;//tex2D(Diffuse2Sampler, TexOffsetA).a;
	//height *= sin(0.5*time_var + 10*In.Tex0.x);
	float offset = height * volume + bias;
	
	//APPLY PARALLAX TO TEXCOORDS
	In.Tex0.y *= 1.333;
	oceanfloorcord = In.Tex0 - offset * viewVecOceanFloor.xy;
	
		if (In.Color.r > 0.08)
		{
		Output.RGBColor.rgb += (In.Color.r-0.08)*(tex2D(SpecularTextureSampler,oceanfloorcord));
		//extra foam
		Output.RGBColor.rgb += 0.15*((In.Color.r-0.08)* tex2D(MeshTextureSampler, FoamOffset).a);
		}
	}
	

//OCEAN FLOOR PARALLAX END
  // Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*In.LightDif.rgb,0.5);

    Output.RGBColor.rgb = saturate(Output.RGBColor.rgb);
	 Output.RGBColor.rgb = lerp(Output.RGBColor.rgb,Output.RGBColor.rgb*In.LightDif.rgb,0.75);

Output.RGBColor.g *= 0.95;
	Output.RGBColor.a = 1;			
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = saturate(Output.RGBColor.a);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}




technique map_water_new
{
	pass P0
	{
		VertexShader = compile vs_3_0 vs_map_water_new(true);
		PixelShader = compile ps_3_0 ps_map_water_new(true);
	}
}
technique map_water_new_high
{
	pass P0
	{
		VertexShader = compile vs_3_0 vs_map_water_new(true);
		PixelShader = compile ps_3_0 ps_map_water_new(true);
	}
}




technique map_water_river_new
{
	pass P0
	{
		VertexShader = compile vs_3_0 vs_map_water_new(true);
		PixelShader = compile ps_3_0 ps_map_water_new(true);
	}
}
technique map_water_river_new_high
{		
	pass P0
	{
		VertexShader = compile vs_3_0 vs_map_water_new(true);
		PixelShader = compile ps_3_0 ps_map_water_new(true);
	}
}

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef SOFT_PARTICLE_SHADERS
struct VS_DEPTHED_FLARE
{
	float4 Pos					: POSITION;
	float4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
	
	float4 projCoord			: TEXCOORD1;
	float  Depth				: TEXCOORD2;
};

VS_DEPTHED_FLARE vs_main_depthed_flare(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_DEPTHED_FLARE Out;

	Out.Pos = mul(matWorldViewProj, vPosition);


	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;
	
	
	if(use_depth_effects) {
		Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
		Out.Depth = Out.Pos.z * far_clip_Inv;
	}

	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_main_depthed_flare(VS_DEPTHED_FLARE In, uniform const bool sun_like, uniform const bool blend_adding) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor *= tex2D(MeshTextureSampler, In.Tex0);

	if(!blend_adding) {
		//this shader replaces "ps_main_no_shadow" which uses gamma correction..
		OUTPUT_GAMMA(Output.RGBColor.rgb);
	}
	
	if(use_depth_effects) {	//add volume to in.depth?
		float depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
		
		float alpha_factor;
		
		if(sun_like) {
			float my_depth = 0;	//STR?: wignette like volume? tc!
			// Retail reads the depth as an ATTENUATION and never as an occlusion test, so a
			// hill that blocks the sun outright still takes the glow in proportion to how far
			// away it stands - and the furthest ground of all, the ridge against the sky, takes
			// the most. The ceiling is what the twilight shafts already use for the same
			// question: a surface is entitled to the air in FRONT of it, not to a share of the
			// light it is hiding. The sky keeps the whole flare, because past the far clip
			// there is nothing in the way, and it keeps it as depth rather than as one so that
			// this line can only ever take light away, never add it.
			alpha_factor = (depth >= 0.999f) ? depth : min(depth, fWse2SunFlareAirlight);
			float fog_factor = 1.001f - (10.f * (fFogDensity+0.001f));	//0.1 -> 0.0  & 0.01 -> 1.0
			alpha_factor *= fog_factor;
		}
		else {
			alpha_factor = saturate((depth-In.Depth) * 4096); 
		}
		
		if(blend_adding)  {
			Output.RGBColor *= alpha_factor;	//pre-multiplied alpha
		}
		else  {
			Output.RGBColor.a *= alpha_factor;
		}
	}
	
	//Output.RGBColor.rgb = float3(0.8,0,0);
	//Output.RGBColor.w = 1;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}


VertexShader vs_main_depthed_flare_compiled = compile VS_PROFILE vs_main_depthed_flare();

technique soft_sunflare
{
	pass P0
	{
		VertexShader = vs_main_depthed_flare_compiled;
		PixelShader = compile PS_PROFILE ps_main_depthed_flare(true,true);
	}
}


technique soft_particle_add
{
	pass P0
	{
		VertexShader = vs_main_depthed_flare_compiled;
		PixelShader = compile PS_PROFILE ps_main_depthed_flare(false,true);
	}
}

technique soft_particle_modulate
{
	pass P0
	{
		VertexShader = vs_main_depthed_flare_compiled;
		PixelShader = compile PS_PROFILE ps_main_depthed_flare(false,false);
	}
}
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef OCEAN_SHADERS

struct VS_OUTPUT_OCEAN
{
	float4 Pos          : POSITION;
	float2 Tex0         : TEXCOORD0;
	float3 LightDir		: TEXCOORD1;
	float4 LightDif		: TEXCOORD2;//light diffuse for bump
	float3 CameraDir	: TEXCOORD3;
	float4 PosWater		: TEXCOORD4;//position according to the water camera
	
	float  Fog          : FOG;
};

inline float get_wave_height_temp(const float pos[2], const float coef, const float freq1, const float freq2, const float time)
{
	return coef * sin( (pos[0]+pos[1]) * freq1 + time) * cos( (pos[0]-pos[1]) * freq2 + (time+4));// + (coef * 0.05 * sin( (pos[0]*pos[1]) * (freq1 * 200 * time) + time));
}
VS_OUTPUT_OCEAN vs_main_ocean(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_OCEAN Out = (VS_OUTPUT_OCEAN) 0;

	float4 vWorldPos = mul(matWorld,vPosition);
	
	float3 viewVec = vCameraPos.xyz - vWorldPos.xyz;
	float wave_distance_factor = (1.0f - saturate(length(viewVec) * 0.01));	//no wave after 100 meters
	
	float pos_vector[2] = {vWorldPos.x, vWorldPos.y};
	vWorldPos.z += get_wave_height_temp(pos_vector, debug_vector.z, debug_vector.x, debug_vector.y, time_var) * wave_distance_factor; 

	Out.Pos = mul(matViewProj, vWorldPos);
	
	Out.PosWater = mul(matWaterViewProj, vWorldPos);

	
	//calculate new normal:
	float3 vNormal;
	if(wave_distance_factor > 0.0f)
	{
		float3 near_wave_heights[2];
		near_wave_heights[0].xy = vWorldPos.xy + float2(0.1f, 0.0f);
		near_wave_heights[1].xy = vWorldPos.xy + float2(0.0f, 1.0f);
		
		float pos_vector0[2] = {near_wave_heights[0].x, near_wave_heights[0].y};
		near_wave_heights[0].z = get_wave_height_temp(pos_vector0, debug_vector.z, debug_vector.x, debug_vector.y, time_var);
		float pos_vector1[2] = {near_wave_heights[1].x, near_wave_heights[1].y};
		near_wave_heights[1].z = get_wave_height_temp(pos_vector1, debug_vector.z, debug_vector.x, debug_vector.y, time_var);
		
		float3 v0 = normalize(near_wave_heights[0] - vWorldPos.xyz);
		float3 v1 = normalize(near_wave_heights[1] - vWorldPos.xyz);
		
		vNormal = cross(v0,v1);
	}
	else 
	{
		vNormal = float3(0,0,1);
	}
	
	
	float3 vWorldN = vNormal; //float3(0,0,1); //normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_tangent  = float3(1,0,0); //normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3 vWorld_binormal = normalize(cross(vWorld_tangent, vNormal)); //float3(0,1,0); //normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	float3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);

	Out.Tex0 = vWorldPos.xy; //tc + texture_offset.xy;	

	Out.LightDir = 0;
	Out.LightDif = vAmbientColor;

	//directional lights, compute diffuse color
	Out.LightDir += mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor;
	Out.LightDir = normalize(Out.LightDir);

	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	
	//Out.PosWater.xyz = vNormal;
	
	return Out;
}
PS_OUTPUT ps_main_ocean( VS_OUTPUT_OCEAN In )
{ 
	PS_OUTPUT Output;
	
	const float texture_factor = 1.0f;
	
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * texture_factor).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	
	
	static const float detail_factor = 16 * texture_factor;
	float3 detail_normal;
	detail_normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0 * detail_factor).ag - 1.0f);
	detail_normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	
	float NdotL = saturate(dot(normal, In.LightDir));
	
	
	float4 tex = tex2D(ReflectionTextureSampler, 0.5f * normal.xy + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
	INPUT_OUTPUT_GAMMA(tex.rgb);
	
	Output.RGBColor = 0.01f * NdotL * In.LightDif;
	
	float3 vView = normalize(In.CameraDir);

	// Fresnel term
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);

	Output.RGBColor.rgb += (tex.rgb * fresnel);
	Output.RGBColor.w = 1.0f - 0.3f * In.CameraDir.z;
	
	float3 cWaterColor = 2 * float3(20.0f/255.0f, 45.0f/255.0f, 100.0f/255.0f) * vSunColor;
	//float3 cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor,  saturate(dot(vView, normal)));
	
	float fog_fresnel_factor = saturate(dot(In.CameraDir, normal));
	fog_fresnel_factor *= fog_fresnel_factor;
	fog_fresnel_factor *= fog_fresnel_factor;
	Output.RGBColor.rgb += cWaterColor * fog_fresnel_factor;
	
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	Output.RGBColor.a = 1;
	
	
	//Output.RGBColor.rgb = dot(In.PosWater.xyz, float3(0,0,1));
	//Output.RGBColor.rgb = NdotL * vSunColor;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
technique simple_ocean
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_ocean();
		PixelShader = compile PS_PROFILE ps_main_ocean();
	}
}
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef NEWTREE_SHADERS


VS_OUTPUT_FLORA vs_flora_billboards(uniform const int PcfMode, 
												float4 vPosition : POSITION, 
												float3 vNormal : NORMAL, 
												float2 tc : TEXCOORD0, 
												float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	float dist_to_vertex = length(view_vec);
	
	/*if(dist_to_vertex < flora_detail_clip)
	{
		//Out.Pos = float4(0,0,-1,1);	// str: we can just blend but "more vs instruction" generates less pixel to process, so faster
		Out.Color.a = 0.0f;
		//return Out;
	}*/
	
	float alpha_val = saturate(0.5f + ((dist_to_vertex - flora_detail_fade) / flora_detail_fade_inv ));
	 
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	
	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	

	Out.Tex0 = tc;

	float4 diffuse_light = vAmbientColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	
	//apply material color
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	Out.Color.a *= alpha_val;

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	float3 P = mul(matWorldView, vPosition); //position in view space
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


DEFINE_TECHNIQUES(tree_billboards_flora, vs_flora_billboards, ps_flora)

VS_OUTPUT_BUMP vs_main_bump_billboards (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0, float4 vPointLightDir : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	float dist_to_vertex = length(view_vec);
	
	if(dist_to_vertex < flora_detail_clip)
	{
		Out.Pos = float4(0,0,-1,1);	// str: we can just blend but "more vs instruction" generates less pixel to process, so faster
		CLAMP_COLOR_OUTPUT(Out.VertexColor);
		return Out;
	}
	
	float alpha_val = saturate(0.5f + ((dist_to_vertex - flora_detail_fade) / flora_detail_fade_inv ));
	 

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;


	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	float3 P = mul(matWorldView, vPosition); //position in view space

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	if (PcfMode != PCF_NONE)
	{	
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.SunLightDir = mul(TBNMatrix, -vSunDir);
	Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
#if defined (SHADER_MODEL_3)
	if (bStaticMeshPointLights && iLightPointCount > 0)
	{
		const int light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[light_index] - vWorldPos.xyz;
		float LD = dot(point_to_light, point_to_light);
		float atten = saturate(1.0f / LD) * point_light_window(LD, vLightRangeSqInv[light_index]);

		// Tangent space, like SunLightDir above, because that is the space the normal read
		// out of the map lives in. The baked channel is not transformed at all, which is why
		// a baked lamp has never agreed with the bumps it was supposed to be lighting.
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light)) * atten;
	}
	else
#endif
	{
	Out.PointLightDir.rgb = 2.0f * vPointLightDir.rgb - 1.0f;
	}
	Out.PointLightDir.a = vPointLightDir.a;
	#endif
	
	Out.VertexColor = vVertexColor;
	Out.VertexColor.a *= alpha_val;
	
	//STR: note that these are not in TBN space.. (used for fresnel only..)
	Out.ViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	Out.WorldNormal = vWorldN;

	//apply fog
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}

DEFINE_TECHNIQUES(tree_billboards_dot3_alpha, vs_main_bump_billboards, ps_main_bump_simple)


#endif
