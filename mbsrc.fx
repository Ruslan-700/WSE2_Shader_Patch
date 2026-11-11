///////////////////////////////////////////////////////////////////////////////////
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
// fxc /D PS_2_X=ps_2_a    /T fx_2_0 /Fo mb_wse2_2a.fxo  mbsrc.fx
// fxc /D PS_2_X=ps_2_b    /T fx_2_0 /Fo mb_wse2_2b.fxo  mbsrc.fx
// fxc /D SHADER_MODEL_3   /T fx_2_0 /Fo mb_wse2_3_0.fxo mbsrc.fx
// pause>nul
///////////////////////////////////////////////////////////////////////////////////


///////////////////////////////////////////////////////////////////////////////////
// Shader model. The compile profiles are named below by the job they do rather than
// by a version, so that one source yields both the shader model 2 pair and a shader
// model 3 build from the same technique declarations.
//
// SHADER_MODEL_3 collapses all four onto vs_3_0/ps_3_0. Nothing is left to choose
// between there: the split only ever existed to work around the 64 instruction
// ceiling of ps_2_0 and the registers ps_2_a adds, and a card that runs ps_3_0 runs
// every shader here. An effect holding ps_3_0 shaders will not load at all below
// shader model 3, which is why it is built under a name of its own and the two go
// out side by side - see compile_fx.bat.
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

	#define VS_PROFILE			vs_2_0	// what nearly every vertex shader builds at
	#define VS_PROFILE_EXT		vs_2_a	// the NVIDIA PCF vertex shaders, which outgrow vs_2_0
	#define PS_PROFILE			ps_2_0	// the baseline pixel shader profile
	#define PS_PROFILE_EXT		ps_2_a	// the NVIDIA PCF pixel shaders
	#define PS_PROFILE_HIGH		PS_2_X	// ps_2_a or ps_2_b by build, where ps_2_0 falls short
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

// How much brighter a highlight gets at a grazing angle than head on. A real dielectric
// goes from about a twenty fifth of its light to all of it, which is a factor of twenty
// five; this is an artist tuned specular already, so it only wants a nudge.
#define SPECULAR_FRESNEL_MAX		3.0f
// A hemisphere is a wide source, so its highlight is a wide lobe rather than the pinpoint
// the sun gets. A quarter of the material power, and uniform only arithmetic, so the
// multiply lands in the preshader rather than in the pixel.
#define SKY_SPECULAR_POWER_SCALE	0.25f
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
//
// The loop is not meant to run. It is meant to overrun the 64 instruction budget of
// ps_2_0 and fail the build, so that a technique which makes one of these branches
// reachable cannot ship quietly. Shader model 3 has room for a thousand iterations,
// and fxc accepts that many slots without a word, so there the same text costs frames
// instead of failing - no instruction limit can be made to trip at ps_3_0 either, with
// or without [unroll]. So shader model 3 marks the pixel instead: one instruction, in a
// branch that folds away in every shipped permutation, and magenta is not missed.
#if defined (SHADER_MODEL_3)
	#define GIVE_ERROR_HERE {Output.RGBColor = float4(1, 0, 1, 1);}
	#define GIVE_ERROR_HERE_VS {Out.Pos = float4(0, 0, 0, 1);}
#else
	#define GIVE_ERROR_HERE {for(int i = 0; i < 1000; i++)		{Output.RGBColor *= Output.RGBColor;}}
	#define GIVE_ERROR_HERE_VS {for(int i = 0; i < 1000; i++)		{Out.Pos *= Out.Pos;}}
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

// Shader model 2 clamped COLOR interpolators to [0,1] in hardware, on write, and this
// shader leans on it: every "Out.Color = min(1, vMaterialColor * vColor * diffuse_light)"
// below is commented out with the unclamped line live under it, because the clamp was
// free and the min cost an instruction out of 64. Shader model 3 has generic output
// registers and does not clamp them, so diffuse_light - a sum of ambient, second light
// and sky light - arrives above 1 and blows the surface out to white; the world map
// shows it first because that sum is largest there. Applied before each return rather
// than at the writes, so anything done to the member afterwards is covered as well.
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

// Shader model 2 had a fixed function stage blend the pixel shader output towards
// D3DRS_FOGCOLOR, driven by the dedicated oFog output register of the vertex shader -
// which a pixel shader could not even read (ps_2_x rejects a FOG input semantic).
// Shader model 3 has no such stage: the factor still arrives, now as an ordinary input
// register, but nothing consumes it, so fog simply vanishes with no error anywhere.
// The blend is therefore done here, last, after gamma, because that is where the fixed
// function stage sat - on the final colour, in the render target's own space.
//
// vFogColor.a mirrors D3DRS_FOGENABLE rather than being a separate switch. Both are
// written from the one place the engine changes that render state, which is what keeps
// this applying to exactly the draws the fixed function stage applied to - including
// the passes where fog was off and this has to do nothing.
#if defined (SHADER_MODEL_3)
	#define APPLY_FOG(col_rgb, fog)	(col_rgb) = lerp(vFogColor.rgb, (col_rgb), apply_fog_tint(saturate(lerp(1.0f, (fog), vFogColor.a))))
#else
	#define APPLY_FOG(col_rgb, fog)
#endif

// Several lighting terms in ps_main_standart are rationed by the ps2x parameter, and
// the comments say why: "we have 64 ins limit". That is the ceiling of ps_2_0 alone -
// the _high techniques pass ps2x true and build at ps_2_a/ps_2_b, where it is 512, and
// the engine only lets those be chosen at iShaderQuality 3 on hardware that offers the
// profile (rglShader::isSuitable). The default is 2, so most players run the cut path.
//
// Shader model 3 has one profile and 512+ slots, so nothing forces the cuts any more.
// The terms wrapped below cost an instruction or two each and are simply taken.
//
// The expensive one, the strongest lamp worked out per pixel, was meant to stay behind
// the quality setting. It could not: once the vertex sum of the other lamps got its own
// interpolator and started arriving outdoors, that sum leaves the strongest lamp out,
// so the per pixel term has to run wherever the sum does or the brightest of the four
// goes missing. The vertex shader cannot be told which, since ps2x is a pixel shader
// parameter and the vertex shaders are shared through precompiled lists.
//
// So under shader model 3 the quality setting no longer changes this shader at all:
// 110 slots either way, for a bump mapped specular material with shadows on. It still
// selects different technique records through the alternatives chain, which is a
// different axis, and new content of its own is for a later phase.
//
// Under shader model 2 this expands to exactly the text that was there before.
#if defined (SHADER_MODEL_3)
	#define HAVE_ROOM_FOR(cond)	true
#else
	#define HAVE_ROOM_FOR(cond)	(cond)
#endif

// For VS_OUTPUT_STANDART alone, whose ShadowTexelPos gave its slot to the point light
// specular. That field was only ever ShadowTexCoord.xy scaled by a uniform, and
// GetSunAmount takes frac() of it; scaling by a constant commutes with interpolation,
// perspective correction included, so working it out here costs one multiply and gives
// the same number the vertex shader used to hand over. The other structures keep their
// own field - they have nothing to spend the slot on.
#if defined (SHADER_MODEL_3)
	#define STANDART_SHADOW_COORD(In)				standart_shadow_coord((In).WorldPos)
	#define STANDART_SHADOW_TEXEL_POS(In, coord)	((coord).xy * fShadowMapSize)
#else
	#define STANDART_SHADOW_COORD(In)				((In).ShadowTexCoord)
	#define STANDART_SHADOW_TEXEL_POS(In, coord)	((In).ShadowTexelPos)
#endif

// The world normal, for the same structure, assembled from the three components the
// vertex shader had left. In the path with no normal map SunLightDir already is the world
// normal - that is what the author put there - so nothing is unpacked at all.
//
// Under shader model 2 the components do not exist and nothing reads this: the sky cube
// is a shader model 3 feature, and the constant keeps those builds byte for byte.
#if defined (SHADER_MODEL_3)
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	((use_bumpmap) ? float3((In).Tex0.zw, (In).SunLightDir.w) : (In).SunLightDir.xyz)
#else
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	float3(0.0f, 0.0f, 1.0f)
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
	float fFogDensity = 0.05f;
	// Here rather than among the shader model 3 parameters, and for the reason the
	// height fog and the waves sit here: this is reached from a script operation, and
	// an operation that silently does nothing for a player on model 2 is a trap
	// rather than a limit. Measured first - the flora vertex shaders reach 58 to 72
	// slots of 256 at model 2, and the worst one in the effect stays at 208.
	// Wind on vegetation. xy: how far a fully weighted vertex travels, in world units,
	// along each axis. z: the spatial frequency of the gust pattern, so that neighbouring
	// plants lean together rather than each on its own. w: how fast that pattern moves.
	//
	// Zero in xy is still air, which is what an engine that does not know this sends.
	float4 vWse2FloraWind = {0.0f, 0.0f, 0.0f, 0.0f};
	// Which way the weather is going, as a unit vector on the ground. The gust pattern
	// travels along it, a plant leans along it, and the swell runs with it. Before this each
	// of the three ran along a world axis, so the rain could be slanting one way while the
	// grass leaned another.
	//
	// (1, 0) is exactly the behaviour that was there before and is what an engine that does
	// not set this leaves behind - the projections below come out as the world x and y they
	// used to be, to the bit.
	float2 vWse2WeatherDir = {1.0f, 0.0f};
// How much of each colour a metre of this water absorbs. Beer's law, and the numbers are
// solved by the engine from the very tint and visibility the underwater fog already uses, so
// that looking down into the water and swimming under it agree with each other instead of
// being two unrelated guesses. Zero absorbs nothing, which is the picture before this existed.
float4 vWse2WaterAbsorb = {0.0f, 0.0f, 0.0f, 0.0f};
	// Here rather than among the shader model 3 parameters, and deliberately - the same
	// reason the height fog sits here. This is reached through a script operation, and an
	// operation that silently does nothing for a player on model 2 is a trap rather than a
	// limit. Measured before moving it: the water vertex shader goes 68 to 111 slots of
	// 256 at model 2, and the worst one in the effect stays at 208, since the ceiling is
	// set by the skinning shader and not by the water.
	// Named for WSE2 rather than plainly, and that is not tidiness: Viking Conquest
	// declares a vWaveInfo of its own and drives it from its module system through
	// set_shader_param_float4. A module effect always wins the lookup, so a plain name
	// here would have had the engine write over their control of the sea every frame.
	// Waves on water. xy: the height of each of the two travelling sines, in world units.
	// zw: their spatial frequency, one over the wavelength times two pi. All zeroes means
	// still water, which is what an engine that does not know this parameter sends.
	float4 vWse2WaveInfo = {0.0f, 0.0f, 0.0f, 0.0f};
	// xy: how fast each of the two sines advances in phase, already worked out by the
	// engine from the wavelength the way water does it. z: one over the distance at which
	// the wave is gone, so the shader multiplies rather than divides.
	//
	// That falloff is not decoration. A wave only reads where the mesh has vertices to
	// carry it: the scene water follows the terrain grid at about two metres a cell and
	// carries it well, while the outer terrain water is twenty five face corners across
	// the whole border and could only alias. The second lies beyond a hundred metres, so
	// fading with distance keeps the wave where the geometry can hold it - which is why
	// retail annotated its own falloff "no wave after 100 meters".
	float4 vWse2WaveMotion = {0.0f, 0.0f, 0.0f, 0.0f};
	// Height fog. x: the height the air starts thickening below, in world units. y: one over
	// the distance it takes to thicken, so the shader multiplies rather than divides. z: how
	// much thicker it gets at the bottom. w: zero when the scene wants none, and zero for a
	// caller that must not have it at all - the world map, whose heights are single digit
	// map units and would be swamped by any threshold meant for a scene in metres.
	//
	// Here rather than among the shader model 3 parameters, and deliberately: this one is
	// reached through a script operation. Every other addition is a quality setting, and a
	// player on model 2 - a card that cannot do better, or an ini that says so - simply
	// goes without it. A module calling an operation gets no such reading: it would do
	// nothing at all there, with nothing to say why. That is a trap, not a limit.
	//
	// All zeroes means off, which is what an engine that does not know this parameter sends.
	float4 vHeightFog = {0.0f, 0.0f, 0.0f, 0.0f};
	// Only shader model 3 blends fog itself and so only it declares the colour; leaving
	// the parameter out of the shader model 2 effect keeps that build byte for byte the
	// one published before any of this, and leaves the engine a NULL handle to read as
	// 'this effect does not want a fog colour'.
#if defined (SHADER_MODEL_3)
	// rgb: D3DRS_FOGCOLOR, in the render target's space, so no gamma is applied to it.
	// a: D3DRS_FOGENABLE. Zero by default so that an engine which never sets it draws
	// without fog rather than through an undefined colour.
	float4 vFogColor = {0.0f, 0.0f, 0.0f, 0.0f};
	// What the medium in the way does to each colour separately, as a power the one fog
	// factor is raised to: rgb are the three powers, w says whether to use them at all.
	//
	// The factor is exp2(-distance * density), so a power per colour is exactly a density
	// per colour. The engine works the three out from the absorption spectrum of the water
	// and the visibility the scene gave that water, and sends them only while the camera is
	// under the surface. Air is the other way about - it scatters the three much alike,
	// which is what one flat factor already says - so above the surface this stays off.
	//
	// Zero in w is what an engine that never heard of this sends, and then the factor goes
	// through untouched rather than through pow(x, 1): the identity in arithmetic, but not
	// in the last bit of a log and an exp.
	float4 vWse2FogTint = {1.0f, 1.0f, 1.0f, 0.0f};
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
	// parameter and scrambles every lamp position - a worse failure than ten registers out
	// of the seventy-odd still free. Zero is the default and means the engine never said,
	// so the window is off and the lamp behaves exactly as it always did.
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
	float fShadowMapSize = 4096;

#if defined (SHADER_MODEL_3)
	// Spreads the shadow lookup over a wider patch of the shadow map than the single texel
	// the stamp in GetSunAmount covers, which is what turns a shadow edge from a staircase
	// into a gradient. A bool rather than a width, because only a bool becomes a boolean
	// constant register: fxc gives `if b0` a real branch and flattens a comparison against
	// an int into both paths plus a select, taps and all. The default is load-bearing the
	// same way grass_detail's is - an engine that knows nothing of this parameter leaves it
	// false and the shader behaves exactly as it always did.
	bool bSoftShadows = false;
	// How far that patch reaches, in texels, per axis. The engine works it out from
	// the size of the shadow map box in metres and the resolution the player picked,
	// so the blur is a width on the ground instead of a width in the map: a generated
	// battle map covers up to 1023 m in the same texels a handmade scene spends on 200,
	// and the same three texels are 29 cm on one and 3.5 m on the other. Per axis,
	// because the box is fitted to the scene and is rarely square.
	//
	// Two, two is what the shader did before anyone sent anything, so an engine that
	// does not know this parameter leaves the old kernel exactly as it was. Both paths
	// below fall back to their plain lookup as it goes down - the NVIDIA one at zero,
	// where all nine taps land on the same spot, the hand filter at one, where its
	// outer weights reach zero and what is left is the bilinear stamp.
	float2 vShadowMapSoftTexels = float2(2.0f, 2.0f);
	// Lets the ambient have a direction. Three things the engine already sends and the
	// standart shaders throw away: the real direction of the sky light instead of straight
	// up, which the author pinned there and marked STR_TEMP and which every other shader
	// in this file uses properly; the fog colour, which is the colour of the air at eye
	// level and so of the sky around the horizon; and the sun, around which the sky is
	// always brighter and warmer than away from it. No new resource, no cube map: a cube
	// built from the four colours the engine has would only be a lookup table for an
	// expression that costs a handful of instructions to evaluate.
	//
	// Off by default, so an engine that does not set it leaves the flat ambient alone.
	bool bDirectionalAmbient = false;
	// Reflectance rises as the view grazes a surface - that is why a cloak catches the
	// light along its folds and mail along the shoulder. Blinn-Phong on its own has no
	// such term, so everything here reflects the same amount from every angle.
	//
	// Off by default, so an engine that does not set it leaves the highlights alone.
	bool bSpecularFresnel = false;
	// The sky is the other half of the light outdoors and the whole of it under cloud, and
	// nothing here ever reflected it: vSkyLightColor appears nine times in this file and
	// every one of them is diffuse. So mail and silk under an overcast sky, or in the shade
	// of a wall, carry no highlight at all and read as painted cloth.
	//
	// Off by default, so an engine that does not set it leaves the highlights alone.
	bool bSkyLightSpecular = false;
	// The sky highlight on its own, everything else black. A term this soft does not read
	// against a lit scene, which is what the water glint taught: three screenshots of it
	// said nothing and the first debug frame said everything.
	bool bSkyLightSpecularDebug = false;
	// The strongest lamp, worked out per pixel, for meshes whose light is baked. Their
	// baked lamp channel is worth about four levels of 255 - measured, not guessed - and
	// the engine refuses them dynamic lighting on top of it, so an interior prop is lit
	// by ambient and nothing else. The channel is also decoded in world space and then
	// dotted against a tangent space normal, the same mistake as the STR_TEMP sky axis.
	//
	// Nothing new is carried for this: PointLightDir is already there and already means
	// the lamp. It is filled from vLightPosDir instead, when the engine says it picked
	// one.
	//
	// Off by default, and the shader falls back to the baked channel whenever the engine
	// sent no lamps, which is what an older exe with this effect does.
	bool bStaticMeshPointLights = false;
	// The lamp term of the bump techniques on its own, everything else black. Twice now
	// a pair of screenshots has failed to say whether this term is there, and a pair
	// taken from one spot is not possible - the key is read at startup and a restart
	// moves the camera.
	bool bStaticMeshPointLightsDebug = false;
	// The sun's own reflection on water. Without it the only sun on a lake is the one
	// percent diffuse term, so an evening sea is lit by the sky and by nothing else, and
	// the one thing everybody has watched water do is missing.
	//
	// Off by default, so an engine that does not set it leaves the water alone.
	bool bWaterSunGlint = false;
	// Draws the glint on its own, water black underneath, for setting the exponent by eye.
	// A sunset cannot be read without it: the water already mirrors a bright sky and the
	// warm path looks much the same whether the term is there or not.
	bool bWaterSunGlintDebug = false;
	// Foam where the water meets the shore. The depth pass already gives how much water
	// stands in front of every pixel - the soft waterline rides on it - so the band reads
	// what is there rather than needing anything new carried in.
	//
	// Off by default, so an engine that does not set it leaves the shoreline as it was.
	bool bWaterFoam = false;
	// The band on its own, water black underneath. Needed for the same reason as the
	// glint's view: foam sits exactly where the water is already fading out, so a
	// screenshot cannot say whether what is there is foam or the fade.
	bool bWaterFoamDebug = false;
	// y: the strength of the foam, and zero is no foam - which is what an engine that does
	// not know this parameter sends. How far the surf reaches is not here: the engine
	// measures it per vertex and it arrives in the water’s second vertex colour.
	float4 vWse2Foam = {0.0f, 0.0f, 0.0f, 0.0f};
	// x: how hard the rain is stippling the water, nought to one and already multiplied by
	// the setting. Zero is dry weather - and what an engine that never heard of this sends.
	float4 vWse2Rain = {0.0f, 0.0f, 0.0f, 0.0f};
	// The sky the engine baked at scene load, as the light a dull surface receives from it
	// rather than as a picture of it. Nine spherical harmonic terms, per channel, already
	// convolved with the cosine lobe and folded into two halves:
	//
	//   base  = t0 + t1 z + t2 z z          what the sky gives all the way round at this height
	//   extra = t3 x + t4 y + t5 (xx - yy) + t6 xy + t7 xz + t8 yz
	//
	// base is the irradiance averaged over the whole horizon at that height - every term
	// with an x or a y integrates away - and that is exactly what the two flat colours of
	// the hemisphere already describe. So dividing by it leaves only the part the
	// hemisphere cannot express at all: which way round the horizon a surface is facing.
	// The multiplier is one on average at every height, by construction and not by a
	// fitted number, so this cannot change how much ambient a scene gets or what colour it
	// is on the whole.
	//
	// Nine terms are also why this is a quadratic in the normal and nothing sharper. The
	// first attempt sampled the cube per pixel, which is a reflection by definition, and
	// clouds duly appeared on a linen shirt.
	//
	// t0.w is the strength, and zero there is no sky - which is what an engine that never
	// heard of this sends, and what the engine itself sends at night and indoors.
	//
	// The tenth entry belongs to the reflection rather than the ambient: xyz is one over
	// the cube's own average, per channel, and w the strength. Zero there is no reflection.
	float4 vWse2SkyCube[10] = {
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
		{0.0f, 0.0f, 0.0f, 0.0f}};
	// The sky cube on its own, as the multiplier it is: mid grey is one, brighter is where
	// the cube lifts the ambient and darker where it lowers it. A view of the ambient
	// itself would be useless here - that lesson cost the reflected ambient a whole
	// attempt - because the question is the difference, not the quantity.
	bool bSkyAmbientCubeDebug = false;
	// How much of a surface's own roughness is believed when it reflects the sky. Zero
	// reflects sharply whatever the material says, which is what this did before.
	float fSkyReflectionBlur = 0.0f;
	// Which mip level of the sky cube carries the lobe the engine filtered. It follows the
	// face size - the second level at the default 64, the third at 128 - so the engine sends
	// it rather than leaving the shader to guess. Two is the guess for an engine that does
	// not send it, which is right wherever the face is left alone.
	float fSkyCubeLobeLevel = 2.0f;
	// How much the weapon's environment term stands on its own as a reflection instead of
	// being a picture lit by whatever light falls on the blade. Zero is retail behaviour to
	// the bit. See the comment where it is used - the attenuation it undoes was protection
	// against a photograph of a sunny day, and the baked cube does not need protecting.
	float fSkyReflectionMirror = 0.0f;
	// How much of a lamp reaches the highlight on a weapon. Zero is what this family did
	// before - its highlight came from the sun alone - so an engine that does not set it
	// leaves the arsenal exactly as it was.
	float fWeaponLampSpecular = 0.0f;
	// How much of a lamp reaches the anisotropic streak on hair. That streak is what tells
	// hair from felt, and until now only the sun could make one: calculate_hair_specular was
	// called with the sun direction and nothing else, so in a hall - where vSunColor is
	// black - a head is lit correctly by the torches and carries no shine at all.
	//
	// Zero is what this did before the setting existed, so an engine that does not set it
	// leaves every head as it was.
	float fWse2HairLampSpecular = 0.0f;
	// The lamp's streak on its own, everything else black. Needed for the reason the water
	// glint needed one: the term is narrow, it sits on a head that is a few hundred pixels
	// at best, and two screenshots of a torchlit hall cannot say whether what moved was this
	// or the flicker of the lamp itself.
	bool bWse2HairLampSpecularDebug = false;
	// How much of a lamp reaches the highlight on skin. The face highlight is worked out
	// from vSunColor and the sun's shadow term alone, so a face beside a torch has the
	// diffuse light of the torch - that part has always been per pixel here - and no
	// highlight whatever. Indoors vSunColor is black, which makes the whole term zero.
	//
	// Zero is what this did before the setting existed.
	float fWse2FaceLampSpecular = 0.0f;
	// How far through a change of probe the engine is, counted backwards: one at the moment
	// the cube is exchanged and nothing once the crossing is done.
	//
	// There is one cube sampler, so the texture cannot be cross faded and has to snap, and
	// on a polished surface that step is visible. This hides it without a second sampler:
	// it drives the roughness to one for the length of the crossing, which sends the
	// reflection to the smooth end of its range - and the smooth end is the nine ambient
	// terms, which the engine IS interpolating. So the sharp sample dissolves exactly where
	// it would have jumped and comes back as the terms arrive. The whole roughness
	// expression is uniform, so this costs nothing per pixel.
	float fSkyCubeTransition = 0.0f;
	// How wide the sky's own highlight is, as a fraction of the material's exponent. The
	// hemisphere is a broad source, so a quarter was the number this started with - but
	// once the baked cube began multiplying this term, the width stopped being a matter of
	// taste. A narrow lobe keeps the whole of the cube's content inside its own footprint,
	// and what should be a reflection then reads as a second picture pasted beside the
	// sun's glint, with an edge of its own. Make it wide and the lobe approaches one
	// everywhere, so the same expression becomes specular map times sky colour times what
	// the cube holds in the mirrored direction - which IS a reflection, reached by turning
	// a number rather than by adding a term. The level stays the engine's either way.
	float fSkySpecularPower = 0.25f;
// How much the sky highlight is confined to metal; see the engine key of the same name.
// Zero is what this did before the setting existed.
	float fSkySpecularMetal = 0.0f;
	// The air between a surface and whatever it reflects: rgb is the fog's own colour and
	// w how far towards it the reflection has gone. Zero in w is
	// clear air, and that is what an engine which never heard of this sends.
	//
	// None of it is baked into the cube, and that is the whole point: a module can change
	// the fog in the middle of a mission with set_fog_distance, the weather gives every
	// mission its own density, and the height fog is a curve rather than a number - a texel
	// written once at load could follow none of the three. The nine ambient terms are given
	// the same fog on the processor, where it costs nothing, so the direction the ambient
	// comes from fades exactly as the visibility does.
	float4 vWse2SkyFog = {0.0f, 0.0f, 0.0f, 0.0f};
	// The foam tile: clusters of white with nothing between them, generated by the engine
	// at device restore and replaceable by a module with its own wse2_foam.dds. Only the
	// alpha is read - foam has no colour of its own, it returns the light that falls on it.
	texture foam_texture;
	// Six faces of sky, rendered from the scene's own dome at load, and the same render the
	// ambient's nine numbers are projected from. Never cubic_texture: that one is bound per
	// material to a mesh's own environment map, and writing the engine's sky into it would
	// take that control away from every mod using it - the mistake vWaveInfo made once.
	// The baked sky, with a mip chain the engine built itself: the faces on the top level and
	// a lobe at the bottom. See get_sky_cube_reflection for what the levels mean.
	texture sky_cube_texture;
	// The threshold the alpha test is about to cut at, as the shader sees it: zero to one,
	// and zero when there is nothing to sharpen. The engine sends the reference it just put
	// in D3DRS_ALPHAREF, so the crossing the sharpening keeps is the one that would have
	// been cut anyway - the edge does not move, it only stops being a staircase.
	//
	// Zero also means "do not touch this draw". Alpha blending reads the same alpha as
	// transparency, and sharpening it there would turn a soft edge into a cutout, so the
	// engine sends zero whenever the material blends.
	float fAlphaTestSharpen = 0.0f;
	// One where this draw's colour arrives multiplied by its own alpha and the division
	// below should undo it, zero where it does not. That is a question about the texture
	// format: DXT1 puts black under the transparency by definition, DXT5 keeps its alpha
	// apart from a colour nobody zeroes. The engine answers it; zero is the safe default.
	float fUnpremultiply = 0.0f;
	// Alpha to coverage is running for this draw, so the alpha a shader that cuts itself
	// out writes is read as how much of the pixel it covers. Leaves and grass never go
	// through the alpha test - they clip against a threshold of their own - so without
	// this the engine has no reason to turn coverage on for them, and never did.
	//
	// The engine finds out which techniques want it by asking the effect whether they use
	// this parameter. That is why it must be named and not inferred: a module with its own
	// effect does not declare it, is answered no, and keeps the cutout it has always had.
	bool bAlphaCoverage = false;
#endif
	// Where the cut out foliage clips itself: x for flora, y for grass, the author's own
	// two numbers, lifted out of the literals they were so that they can be named.
	//
	// Naming them is the point. The engine has to know which techniques cut themselves
	// out - that is how it decides what may write into the depth texture - and it finds
	// out by asking the effect which techniques use this parameter. bAlphaCoverage used to
	// answer that, but only the shader model 3 build declares it, so the question could
	// not be put at all on model 2 while ps_main_water reads that texture in both. A
	// module with its own effect does not declare this either, is answered no, and keeps
	// the depth texture it has always had.
	float2 vWse2FoliageClip = {0.05f, 0.1f};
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
	// How far the loose ends of a head of hair swing, one being the amplitude this was tuned
	// at - about a centimetre at the tip of a long lock. Zero is retail to the bit: the hair
	// stands welded to the skull, which is what an engine that never heard of this leaves
	// behind.
	//
	// Declared in BOTH shader models on purpose, and so the seventh deliberate break in the
	// byte for byte agreement of the model 2 build. The reason is that hair standing still
	// on a walking man reads as dead, and which of two shader models a player's card happens
	// to take is no ground for giving one of them a dead head. It costs a dozen vertex
	// instructions on a single shader, which even the hardware that ends up on model 2 will
	// not notice - Viking Conquest, where this comes from, compiles the same thing at
	// vs_2_0.
	float fWse2HairSway = 0.0f;
#if defined (SHADER_MODEL_3)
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
#endif

// Rescales the alpha around the threshold by its own gradient, so the transition is one
// pixel wide wherever the mip chain has flattened it. The gradient is taken before the
// test, because a derivative inside a branch is not defined; the branch is uniform and
// costs a single comparison. Nothing happens at all when the engine sent nothing, which
// is what an engine that predates this parameter sends.
// How far the alpha must move across one pixel before this counts as the edge of a cutout
// rather than as a gradient somebody painted. A leaf against the sky steps by half or more;
// a soft fade drawn over tens of pixels moves by hundredths.
//
// Without this floor a flat area of middling alpha has no gradient at all, and the rescaling
// sends it to one - which is exactly how a module that leans on alpha to coverage for soft
// transparency gets its black squares back.
#define SHARPEN_MIN_GRADIENT 0.25f

#if defined(SHADER_MODEL_3)
#define SHARPEN_ALPHA_TEST(a) { float alpha_gradient = fwidth(a); if (fAlphaTestSharpen > 0.0f && alpha_gradient > SHARPEN_MIN_GRADIENT) (a) = saturate(((a) - fAlphaTestSharpen) / alpha_gradient + 0.5f); }

// How much of this pixel the cutout covers. Note what happens where the alpha is FLAT:
// the gradient is nothing, the division runs away, and the answer saturates to a whole
// pixel or to none. That is the opposite of the floor above and it is deliberate - it is
// what guarantees that the inside of a leaf stays solid whatever alpha its texture holds
// there, and that only the band where the alpha actually crosses the threshold comes back
// partial. Coverage without it would make a trunk see through.
float foliage_coverage(float alpha, float threshold)
{
	return saturate((alpha - threshold) / max(fwidth(alpha), 0.0001f) + 0.5f);
}

// The clip stays exactly where it was, and the coverage only softens pixels that were going
// to be drawn anyway. Clipping on the coverage instead would let through texels whose alpha
// is below the threshold, and those are the filler the format leaves behind.
//
// Then the colour is divided by the alpha, and that is the part without which none of this
// works. These textures are DXT1: the alpha is one bit and the transparent texel returns
// RGB (0,0,0) by definition, so bilinear filtering near an edge hands back leaf * a - the
// colour arrives already multiplied by its own alpha. Drawn whole, as vanilla draws it, that
// is a dark leaf edge and nobody minds. Drawn at a partial coverage it is black laid over
// the background: the rim around every bush. The division undoes exactly the multiplication
// the filtering did, and where the alpha is one it does nothing.
//
// Floored at a fifth so a texel that is genuinely dark rather than filtered cannot be
// brightened more than fivefold.
//
// THIS FLOOR IS NOT A GUARD AGAINST DIVIDING BY ZERO, so do not lower it to the clip
// threshold on the grounds that the clip already excludes everything smaller. That was
// tried. What the floor bounds is how far we are willing to ASSUME a dark texel is dark
// because filtering mixed the format's black into it, rather than because it was painted
// that way - the premise rgb = leaf * a holds at a filtered edge and nowhere else. At a
// threshold of 0.05 a genuine alpha of 0.06 is multiplied twenty times, and whole bushes
// come out glowing white while their neighbours stay normal, the premise holding for one
// texture and not another.
#define FOLIAGE_CUTOUT(c, t) clip((c).a - (t)); float foliage_cover = foliage_coverage((c).a, t); (c).rgb /= lerp(1.0f, max((c).a, 0.2f), fUnpremultiply);
#define FOLIAGE_COVERAGE_OUT(a) if (bAlphaCoverage) (a) = foliage_cover;
#else
#define SHARPEN_ALPHA_TEST(a)
// Shader model 2 keeps the clip it has always had, to the instruction, so the two builds
// stay byte for byte the same where nothing else changed.
#define FOLIAGE_CUTOUT(c, t) clip((c).a - (t));
#define FOLIAGE_COVERAGE_OUT(a)
#endif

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

// The baked sky, on the register DiffuseTextureSamplerNoWrap holds - declared in every
// branch above and sampled by nothing at all, so this shares a slot with no one. The
// material's own environment cube stays on s6 and is untouched.
sampler SkyCubeSampler : register(fx_DiffuseTextureSamplerNoWrap_RegisterS) = sampler_state
{
	Texture = sky_cube_texture;
	AddressU = CLAMP;
	AddressV = CLAMP;
	AddressW = CLAMP;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
};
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
			// also the widest spacing that tiles - beyond it the taps leave gaps, and the
			// gradient starts to show steps - so the engine only ever asks for less, which
			// overlaps them and narrows the footprint smoothly down to a single tap.
			//
			// Weighted as a triangle, and that weighting is the whole of the shimmer that
			// was reported at the edge of a shadow. Tiling the taps settles coverage, which
			// is what the spacing was chosen for, but averaging them is a box filter: its
			// value is continuous and its slope is not, so as the camera moves a pixel
			// crosses the box's edge and the penumbra steps. The manual path below has
			// always weighted its taps; this is the one that runs wherever there are depth
			// textures, and it did not. Nine multiplies, no new fetches, same footprint -
			// and convolved with the bilinear tent inside each tap it comes out smooth.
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
			// reach the engine gives in texels, taken on the very texel grid the stamp
			// below lands on. The four taps cover a reach of two, and at a reach of one the
			// outer two weights are zero and the inner two are the bilinear stamp itself,
			// so the whole range from soft to plain is one continuous dial.
			//
			// Normalised by the weights that were actually used rather than by a constant.
			// That is what lets the reach be a fraction of a texel: at anything but a whole
			// number the total varies with the sub-texel position, and a constant divisor
			// would make a surface pulse as the camera slid across it. It also corrects the
			// divisor, which was wrong: a reach of two sums to four per axis, not two, so
			// the shadow came out four times too light wherever this path runs - that is,
			// on hardware without depth textures, never on the NVIDIA path above.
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
		sourcevals[0] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[1] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord + float2(fShadowMapNextPixel, 0)).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[2] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord + float2(0, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0f: 1.0f;
		sourcevals[3] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord + float2(fShadowMapNextPixel, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0f: 1.0f;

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

// How far this vertex is blown. The weight comes in on COLOR1 and is baked by the engine
// when it merges the plants into a collection mesh: zero at the base, one at the top of
// that plant, so the stem stays planted and only what is above it travels.
//
// The phase is taken from the world position, so a gust crosses a field rather than every
// plant swaying in step; and the second axis runs at half the rate and half the distance,
// which turns a straight shake into a lean and a recover.
// The sun seen through the leaf. vSunDir points the way the light travels, so the eye
// lies along it when the sun is directly behind the crown and the dot is one; walk
// round the tree and it falls away. No normal is needed and none exists here.
float3 flora_translucency(const float3 vWorldPos)
{
	float3 viewDir = normalize(vCameraPos.xyz - vWorldPos);

	return vSunColor.rgb * (FLORA_TRANSLUCENCY
		* pow(saturate(dot(viewDir, vSunDir)), FLORA_TRANSLUCENCY_POWER));
}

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

#if defined (SHADER_MODEL_3)
// The one fog factor made three. See vWse2FogTint for what the powers are.
//
// Water takes the red out of a view within a couple of metres and the blue hardly at all,
// so what a diver sees is not grey haze thickening with distance but a view losing its
// colours in order, the far wall of a river bottom going green and then blue before it
// goes. The half of this seen from ABOVE the surface has been solving the same spectrum
// since the water shader began reading the thickness out of the depth pass; this is the
// same statement made about the medium the camera itself stands in, so that the two sides
// of one surface stop being described by two different models.
//
// The gate is written as a blend and not as a branch on purpose. fxc flattens a small
// branch body whenever it feels like it, and a flattened one would hand every draw above
// the water pow(x, 1) - the identity in arithmetic, and not in the last bit of a log and
// an exponential. Blended against zero the factor comes back bit for bit, whatever the
// compiler decides to do with the body, and bit for bit is what the whole world map and
// every dry scene are owed.
float3 apply_fog_tint(float factor)
{
	return lerp(factor, pow(factor, vWse2FogTint.rgb), vWse2FogTint.w);
}
#endif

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

// The light is an argument rather than vSunColor read from inside, and that is the whole
// of what this function needed: everything else in it describes the HAIR - where the
// strands lie, how coarse they are, how the tangent shifts - and none of it cares which
// light is asking.
//
// The body below is retail's, line for line, and it is kept that way on purpose. The first
// version of this change also hoisted the noise sample so that a second light could share
// the two texture reads, and that alone made fxc schedule the whole function differently
// and moved both shader model 2 builds. Passing the colour in costs nothing - measured the
// same way. So a lamp reads the two textures a second time, which is two more fetches of
// texels this pixel has already touched, and both builds stay byte for byte the ones
// published before.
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

float rglSquare(float x) { return x * x; }

#if defined (SHADER_MODEL_3)
// The sun's shadow coordinates, worked out from the world position instead of carried.
//
// They were never anything else: a uniform matrix times the position, which is a pure
// function of the two and so belongs wherever it is cheapest. Carrying them cost a whole
// interpolator register in a structure that is at ten of ten, and the world position that
// takes its place is wanted by three things at once, while these are wanted by one.
float4 standart_shadow_coord(float4 worldPos)
{
	float4 shadowPos = mul(matSunViewProj, float4(worldPos.xyz, 1.0f));

	// Only the lookup is rebuilt here. The depth stays as the vertex shader left it, in w,
	// and that split is not caution - it was measured: deriving the depth per pixel as
	// well made the edge of every shadow shimmer. An error of a fraction of a texel in xy
	// moves the sample and nobody sees it, while the same error in the depth flips the
	// comparison the bias is tuned against, and on a surface nearly edge-on to the sun
	// that comparison is already on a knife edge. The compiler drops the rows it does not
	// need, so this costs two dot products rather than four.
	shadowPos.z = worldPos.w;
	shadowPos.w = 1.0f;
	return shadowPos;
}
#endif

#if defined (SHADER_MODEL_3)
// How much more, or less, light this surface gets from the sky than a surface at the same
// height facing the other way. One means "the flat hemisphere had it right".
float3 get_sky_cube_shape(float3 worldNormal)
{
	// Normalised because the spherical harmonics are written for a unit direction, and an
	// interpolated vertex normal is not quite one.
	float3 n = normalize(worldNormal);

	// What the sky gives at this height whichever way round one turns. The hemisphere
	// already says this, out of its ground colour and its sky colour, so it is the
	// denominator rather than part of the answer.
	float3 base = vWse2SkyCube[0].xyz + vWse2SkyCube[1].xyz * n.z + vWse2SkyCube[2].xyz * (n.z * n.z);

	// And everything that depends on which way round the horizon the surface faces, which
	// is the one thing two flat colours cannot say at all.
	float3 extra = vWse2SkyCube[3].xyz * n.x + vWse2SkyCube[4].xyz * n.y
		+ vWse2SkyCube[5].xyz * (n.x * n.x - n.y * n.y) + vWse2SkyCube[6].xyz * (n.x * n.y)
		+ vWse2SkyCube[7].xyz * (n.x * n.z) + vWse2SkyCube[8].xyz * (n.y * n.z);

	// One plus the second over the first. With no sky baked every term is zero, base
	// included, and the max leaves exactly one.
	return 1.0f + extra * (vWse2SkyCube[0].w / max(base, 0.0001f));
}
#endif

#if defined (SHADER_MODEL_3)
// Where the lobe sits on the roughness scale: the engine filters the bottom level of the
// chain at a Phong exponent of twenty, and the shader turns an exponent into a roughness as
// sqrt(2 / (p + 2)). One number shared with the engine, and this is the half of it that has
// to agree; which LEVEL that bottom is arrives in fSkyCubeLobeLevel, because it follows the
// face size.
#define SKY_CUBE_LOBE_ROUGHNESS 0.3015f

// What the sky looks like to a mirror of a given roughness, as a multiplier around one.
//
// A polished surface reflects a POINT of the sky; a rough one reflects a patch, and the
// rougher it is the wider the patch and the smoother what comes back. The usual way to say
// that is a prefiltered mip chain on the cube, and that is the one thing not worth doing
// here: mip generation on a cube render target is the driver's business in D3D9 and not
// every one of them obliges, and the low levels would have to be filtered face by face,
// which shows the seams between faces exactly where the reflection is blurriest.
//
// The smooth end of the range is already in hand. The second order fit of this same cube -
// the nine terms the ambient is made of - is what the sky looks like to something that
// reflects EVERYTHING in front of it, it is seamless by construction, and it costs no
// texture at all. So roughness interpolates between the sharp sample and that fit.
float3 get_sky_cube_reflection(float3 reflectDir, float roughness)
{
	float3 n = normalize(reflectDir);
	// The mirror in x, as everywhere the cube is read: the faces were written through it.
	float3 mirrored = float3(-n.x, n.yz);
	// Which level of the cube this material reflects from, asked for by name rather than left
	// to the derivatives. The top level is the faces as they were rendered - a pinhole - and
	// the bottom one is them filtered to a lobe of fifteen degrees; the hardware blends
	// between the two for anything in between, which is what a chain is for.
	//
	// This is the level the range was missing. A pinhole and a hemisphere were the only two
	// things to interpolate between, so a polished blade - fourteen degrees of lobe at power
	// thirty - took three quarters of a POINT sample. Invisible under a smooth sky and
	// ruinous under a sharp one: a night sky averages 0.04 with the moon at 0.98, so any
	// facet catching the moon came back twenty four times too bright. Uniform, so the divide
	// is done once on the processor.
	float lobeLevel = saturate(roughness / SKY_CUBE_LOBE_ROUGHNESS) * fSkyCubeLobeLevel;
	float3 sharp = texCUBElod(SkyCubeSampler, float4(mirrored, lobeLevel)).rgb * vWse2SkyCube[9].xyz;

	if (roughness <= 0.0f)
		return sharp;

	float3 base = vWse2SkyCube[0].xyz + vWse2SkyCube[1].xyz * n.z + vWse2SkyCube[2].xyz * (n.z * n.z);
	float3 extra = vWse2SkyCube[3].xyz * n.x + vWse2SkyCube[4].xyz * n.y
		+ vWse2SkyCube[5].xyz * (n.x * n.x - n.y * n.y) + vWse2SkyCube[6].xyz * (n.x * n.y)
		+ vWse2SkyCube[7].xyz * (n.x * n.z) + vWse2SkyCube[8].xyz * (n.y * n.z);
	// Divided by the fit's own mean over the whole sphere - where the linear term
	// integrates to nothing and z squared to a third - so the smooth end sits around one
	// exactly as the sharp end does, and nothing in the picture changes brightness as a
	// surface is made rougher. Unlike the ambient's shape, which divides by the average at
	// each height: there the vertical gradient belongs to the hemisphere and has to go,
	// here it is part of what a mirror sees and has to stay.
	float3 mean = vWse2SkyCube[0].xyz + vWse2SkyCube[2].xyz * (1.0f / 3.0f);
	float3 smooth = (base + extra) / max(mean, 0.0001f);
	// And past the lobe, towards everything in front of the surface at once. A material
	// rougher than the bottom level stands for walks from that level towards the fit instead
	// of from a point towards it, which is the whole difference. Uniform, like the level
	// above it, so the shader pays for neither.
	float toSmooth = saturate((roughness - SKY_CUBE_LOBE_ROUGHNESS) / (1.0f - SKY_CUBE_LOBE_ROUGHNESS));

	return lerp(sharp, smooth, toSmooth);
}

// The fog in the scale THIS cube is read in. The cube arrives divided by its own average so
// that it multiplies a highlight without changing its level, and the fog has to be divided
// by the same average or it would not mean the same thing. Both are uniform, so the product
// is worked out once on the processor and not per pixel.
//
// The weapon's sphere map does not use this one: there the reflection IS the picture rather
// than a multiplier on it, so the fog goes in at its own strength and replaces it.
float3 fog_the_mirror(float3 mirrored)
{
	return lerp(mirrored, vWse2SkyFog.rgb * vWse2SkyCube[9].xyz, vWse2SkyFog.a);
}

// Blinn's exponent is not a roughness, but it is the only statement a material makes about
// how sharp its highlight is, and the two are related by the width of the lobe. Uniform, so
// the root and the divide are done once per material on the processor rather than per pixel.
float get_sky_cube_roughness()
{
	// The material's own roughness, except while a probe is changing hands - see
	// fSkyCubeTransition. Uniform throughout, so D3DX works it out once on the processor.
	return saturate(max(sqrt(2.0f / (fMaterialPower + 2.0f)) * fSkyReflectionBlur, fSkyCubeTransition));
}

// The place in the mirror, in the scale of the picture it replaces.
//
// What it replaces is earthenvmap, and it is worth saying what that is: a blurred photograph
// of a Native village - its trees, its palisade, its path - pasted on a sphere map built in
// VIEW space, so it does not move when the blade turns and it shows a place the player has
// never been. Nine of the ten copies found in third party modules are that same photograph
// recoloured (correlation 0.995 to 1.000 against stock), and of the three modules WSE2
// supports none ships one at all: for Native, Napoleonic Wars and Viking Conquest the slot
// always holds the stock village.
//
// So the cube takes its place - its own colour and its own contrast, at the LEVEL the picture
// had. Two things make that exact rather than fitted. The level is the picture's own average,
// read from its coarsest mip, so a module that wanted a dark environment or a golden one
// keeps precisely as much light on its blades as it asked for and only the content changes -
// the same bargain the ambient and the sky highlight strike. And the cube's mean is divided
// out at unit brightness rather than per channel, which is what keeps its hue: the cube
// arrives divided by its average in each channel, and using it as it comes would hand back a
// sunset as neutral grey.
//
// At strength zero this is the stock texture, texel for texel, without a branch of its own -
// which is also what an interior with no bake, a night too dark to read and the frame after a
// device reset get.
float3 mirror_the_place(float3 picture, float3 pictureLevel, float3 worldReflect)
{
	float3 mirrored = get_sky_cube_reflection(worldReflect, get_sky_cube_roughness());
	// Uniform throughout, so the reciprocal, the dot and the divide are worked out once on
	// the processor and cost the shader nothing.
	float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;
	float3 hue = cubeMean / dot(cubeMean, 1.0f / 3.0f);

	return lerp(picture, mirrored * hue * dot(pictureLevel, 1.0f / 3.0f), vWse2SkyCube[9].w);
}

#endif

float4 get_ambientTerm( int ambientTermType, float3 normal, float3 DirToSky, float sun_amount,
						float3 DirToSun, float3 worldNormal )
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
			// A surface facing the horizon sees neither the zenith nor the ground but the
			// band of air between them, whose colour the fog already describes. Taken as a
			// hue and applied as a tint, never as a level: the fog colour is an absolute
			// radiance, and indoors the ambient is a hundredth of it, so blending toward it
			// would have put daylight on a cellar wall. Normalising by its own brightness
			// leaves a multiplier that averages one, so this can only shift the colour.
			// It is uniform only and costs nothing in the shader.
			float3 fogHue = vFogColor.rgb / (dot(vFogColor.rgb, 0.3333f) + 0.001f);
			hemiColor.rgb *= lerp(1.0f, fogHue, 1.0f - abs(dot(normal, DirToSky)));

			// And the sky is brightest around the sun. This is scattered light, not the sun
			// itself, so it is not multiplied by the shadow term - a wall in shadow still
			// faces that part of the sky. Wide and weak on purpose: it is meant to tint a
			// face, not to light it.
			hemiColor += vSunColor * (0.15f * rglSquare(saturate(dot(normal, DirToSun))));
		}

		// The sky's own direction, where the engine baked it. This multiplies rather than
		// replaces: the hemisphere follows the normal map while this is a smooth function
		// of the vertex normal, so the product keeps the bump detail of the one and the
		// direction of the other.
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
							PixelShader = compile PS_PROFILE ps_name(PCF_NONE);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_DEFAULT); \
							PixelShader = compile PS_PROFILE ps_name(PCF_DEFAULT);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_NVIDIA); \
							PixelShader = compile PS_PROFILE_EXT ps_name(PCF_NVIDIA);} } 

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

	float3 P = mul(matWorldView, vPosition); //position in view space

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

	float3 P = mul(matWorldView, vObjectPos); //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float d = length(P);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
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
	float3 P = mul(matWorldView, vPosition); //position in view space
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
	float3 P = mul(matWorldView, vPosition); //position in view space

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
// How far the painted tile reaches along the shore before it repeats, in metres. Across the
// shore it does not repeat at all: that axis is the band itself, so one strip of surf lies
// across it however wide the band is set.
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
struct VS_OUTPUT_WATER
{
	float4 Pos          : POSITION;
#if defined(SHADER_MODEL_3)
	// z carries the swell: how far the wave has lifted this vertex, in the units the depth
	// is kept in. The foam wants it and the fade must not have it - the waterline is drawn
	// against the resting water on purpose, that being what stopped the shoreline alpha
	// pulsing with every crest - so it rides beside the depth instead of inside it.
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
#if defined(SHADER_MODEL_3)
	// x is the depth, and yzw are the sun's shadow map coordinates riding in the three
	// components it was never using. They fit because the sun projects orthographically,
	// so the fourth component is always one and tex2Dproj divides by nothing; and they
	// had to fit here rather than take a register of their own, because the water is at
	// nine interpolators of ten and the last one is wanted elsewhere.
	float4 Depth		: TEXCOORD6;
#else
	float  Depth    	: TEXCOORD6; 
#endif
#if defined(SHADER_MODEL_3)
	// The way to the camera in tangent space, and deliberately not normalised. CameraDir
	// above is normalised first and interpolated after, which is accurate only while the
	// vertices are close together; the outer terrain's water is 25 face corners across the
	// whole border, hundreds of metres to a quad, and between them that direction is wrong
	// by degrees. Smooth terms shrug it off. A lobe two degrees wide has nowhere to land.
	//
	// Tangent space is constant across flat water, so this offset is linear in the vertex
	// position and interpolates exactly. Normalising it per pixel gives the true direction
	// at every pixel rather than at every vertex.
	//
	// w is how open this water is, which the foam needs and which is a vertex quantity: the
	// calmness the engine baked, weighted the same way the wave weights it. It rides here
	// because this register had a component going spare and the water is at nine of ten.
	float4 ViewOffset	: TEXCOORD7;
#endif
};
VS_OUTPUT_WATER vs_main_water(float4 vPosition : POSITION, float3 vNormal : NORMAL, float4 vColor : COLOR, float4 vCalmness : COLOR1, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL)
{
	VS_OUTPUT_WATER Out = (VS_OUTPUT_WATER) 0;

	// Two travelling sines crossed at right angles, summed rather than multiplied: a
	// product has nodes where the water goes flat, and a sum does not. The phase comes
	// from the world position so neighbouring water meshes agree along their seam, and
	// the height goes into object z - the same thing for every water surface the engine
	// builds, all of which are horizontal.
	//
	// How calm this piece of water is rides in the alpha of the second vertex colour,
	// baked by the engine from the real depth under the vertex and the distance from it to
	// the nearest dry ground: zero out at sea, one in a puddle. Nothing in a scene says
	// which water is which - sea, lake, river and the pool in a swamp are one mesh on one
	// plane with one material and this one shader - so the generator measures it while it
	// still has the terrain grid in hand, and sea waves stop crossing a bog.
	//
	// The channel carries calmness and not waviness because zero has to be the harmless
	// answer: a water mesh read from a resource has no second colour at all, and an engine
	// older than this effect leaves the weight in vWse2WaveMotion.w at zero. Water nobody
	// measured therefore waves exactly as it did before. That weight is also how a scene
	// takes the wave back - scene_set_water_waves clears it, the author having said for
	// themselves what this water does.
	float3 vWaveWorld = (float3)mul(matWorld, vPosition);
	float wave_fade = (1.0f - saturate(length(vCameraPos.xyz - vWaveWorld) * vWse2WaveMotion.z))
		* (1.0f - vCalmness.a * vWse2WaveMotion.w);
	float2 wave_sin, wave_cos;

	// In the weather's frame, exactly as the wind is: one swell running the way the weather
	// goes and the cross swell at right angles to it. At the default direction (1, 0) the
	// pair is the world x and y the two sinusoids always used.
	//
	// The amplitudes are no longer equal, and that is deliberate: two equal sines crossed at
	// a right angle make a lattice, not a swell, and its visible crest runs at 45 degrees
	// between them - so the sea expressed no direction at all while the grass ran downwind.
	// The engine now sends three parts along and one across, summing to the same half height.
	float2 wave_along = vWse2WeatherDir;
	float2 wave_across = float2(-wave_along.y, wave_along.x);
	float2 wave_ground = float2(dot(vWaveWorld.xy, wave_along), dot(vWaveWorld.xy, wave_across));

	// Minus, for the reason spelled out in calc_flora_wind: with time added the crests
	// travel backwards along the axis, so the sea ran upwind. The slope below is unaffected -
	// it is the derivative in s, and only the time term changed sign.
	sincos(wave_ground * vWse2WaveInfo.zw - time_var * vWse2WaveMotion.xy, wave_sin, wave_cos);

	float wave_height = dot(vWse2WaveInfo.xy, wave_sin) * wave_fade;

	vPosition.z += wave_height;

	// And the slope, which is that sum differentiated. Viking Conquest moves the vertices
	// and leaves the normal pointing straight up, so its water changes shape without
	// changing how it catches the light - the wave is in the silhouette only. One cosine
	// each, already in hand from the sincos above, makes the surface tilt as well.
	// The slope goes back into the world through the same pair of axes it was measured in.
	float2 wave_slope = vWse2WaveInfo.xy * vWse2WaveInfo.zw * wave_cos * wave_fade;

	vNormal.xy -= wave_along * wave_slope.x + wave_across * wave_slope.y;
	vNormal = normalize(vNormal);

	Out.Pos = mul(matWorldViewProj, vPosition);
	//!Out.Pos = mul(matViewProj, vPosition);
	
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);

	float3 vWorldPos = (float3)mul(matWorld,vPosition);
	float3 point_to_camera_normal = normalize(vCameraPos - vWorldPos);

	float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	
	float3 P = mul(matWorldView, vPosition); //position in view space

	// The tangent and binormal came from the mesh and still lie in the old, flat plane, so
	// once the normal tilts the three stop being square to each other and everything read
	// through them - fresnel, the sun glint, the reflection offset - is skewed by the same
	// amount. Two instructions put the frame back.
	vWorld_tangent = normalize(vWorld_tangent - vWorldN * dot(vWorld_tangent, vWorldN));
	vWorld_binormal = cross(vWorldN, vWorld_tangent);

	float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);
#if defined(SHADER_MODEL_3)
	Out.ViewOffset.xyz = mul(TBNMatrix, vCameraPos - vWorldPos);
	// How much foam this stretch of water is allowed, measured by the engine when it built
	// the surface: how shallow the water is here, times whether the body it belongs to is
	// open water at all. The first alone would ring every hull and post standing in the
	// deep, since nothing in a depth reading tells a shallow bottom from a wall; the second
	// alone would foam a whole puddle. Zero is the carrying default - water nobody measured,
	// and every mesh read from a resource, has no second colour at all.
	Out.ViewOffset.w = vCalmness.r;
#endif

	Out.Tex0.xy = tc + texture_offset.xy;
#if defined(SHADER_MODEL_3)
	// How far the wave has lifted this vertex, in the units the depth is kept in, so the
	// surf can run up the beach and back with the swell while the waterline fade stays
	// on the resting water.
	Out.Tex0.z = wave_height * matWorldViewProj._m22 * far_clip_Inv;

	// And where along the painted strip this vertex sits. All this coordinate does is
	// slide the pattern: which way the strip faces is settled by the other axis, which is
	// the band itself. So it only has to be smooth, and a plain world direction is - a
	// projection onto the measured shore direction is not, that field being the quantised
	// gradient of a chamfer distance, and at tens of metres from the origin a flip of it
	// between two vertices drags the pattern by whole tiles.
	Out.Tex0.w = dot(vWaveWorld.xy, float2(0.77f, 0.64f)) * WATER_FOAM_ALONG_SHORE;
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
		// Deliberately the depth of the water at rest, the wave taken back off. This is
		// the value the pixel shader compares against the bottom to fade the water out
		// where the two come together, and that is a fact about the bottom and the still
		// surface. Give it a crest instead and the fade pulses with the swell: Out.Depth
		// is divided by a far plane of 1000 and the shoreline test scales the difference
		// by 2048, so a crest of 0.15 m swings the opacity by a third - a patch of water
		// running over the shallows, and most visible over anything lying in them, a leaf
		// on the water being exactly where that fade sits in its transition band.
		//
		// _m22 is what object z contributes to clip z under mul(matrix, vector), so this
		// takes off the wave and nothing else, in one instruction, rather than projecting
		// the vertex a second time.
		//
		// The screen coordinates above are deliberately NOT corrected: they ask what is
		// behind this pixel, and the pixel really is where the wave put it.
		Out.Depth.x = (Out.Pos.z - wave_height * matWorldViewProj._m22) * far_clip_Inv;
	}

#if defined(SHADER_MODEL_3)
	// Where this piece of water sits in the sun's own view, so the pixel shader can ask
	// whether anything stands between it and the sun. Outside the branch above, unlike
	// the depth it shares a register with: that one serves the depth effects and this
	// one serves the glint, which is drawn whether those are on or not. Written from
	// the displaced position, because a crest is fifteen centimetres and a shadow texel
	// is tens of them.
	Out.Depth.yzw = mul(matSunViewProj, vPosition).xyz;
#endif
	
	return Out;
}
// How tight the sun's highlight on water is. Large is a hard disc on glass, small is a
// broad sheen; what makes it read as water is that the normal map breaks the lobe into
// a scattered path of sparks rather than one spot. 100 is the author's own figure from
// the line this was written from, and it was chosen against these same normal maps.
static const float WATER_GLINT_POWER = 100.0f;
// The tile sits on the specular register, which the water shader does not use and which the
// engine already keeps wrapping and filtered - so whichever of the two writes the sampler
// state last, the tiling comes out right. The address mode is stated here as well rather
// than relied upon.
#if defined (SHADER_MODEL_3)
sampler FoamTextureSampler : register(fx_SpecularTextureSampler_RegisterS) = sampler_state
{
	Texture = foam_texture;
	AddressU = WRAP;
	AddressV = WRAP;
	MinFilter = LINEAR;
	MagFilter = LINEAR;
	MipFilter = LINEAR;
};
#endif
// How coarse the foam's ripple is and how fast it drifts, read off the same normal map the
// water already samples but at another scale and out of step with itself - so the band gets a
// ragged edge with no texture of its own. The scene water carries about eleven metres to a
// UV unit, so six puts the pattern at roughly two metres, and the drift is a slow metre a
// second. Both set by eye, which is what the debug view is for.
// Rain stipple: small and quick, and the second read runs against the first so the two do
// not settle into one pattern travelling across the water. The scene water carries about
// eleven metres to a UV unit, so thirty puts a dimple at forty centimetres.
static const float WATER_RAIN_SCALE = 30.0f;
static const float WATER_RAIN_SPEED = 0.35f;
static const float WATER_FOAM_NOISE_SCALE = 6.0f;
static const float WATER_FOAM_NOISE_SPEED = 0.05f;

PS_OUTPUT ps_main_water( VS_OUTPUT_WATER In, uniform const bool use_high, uniform const bool apply_depth, uniform const bool mud_factor,
							uniform const int PcfMode = PCF_NONE )
{ 
	PS_OUTPUT Output;
	
	const bool rgb_normalmap = false; //!apply_depth;
	
	float3 normal;
	if(rgb_normalmap)
	{
		normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f);
	}
	else
	{
		normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0f);
		normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
	}
	
	if(!apply_depth)
	{
		normal = float3(0,0,1);
	}

#if defined(SHADER_MODEL_3)
	// Rain stipples the surface. The particles have always fallen and the water they fell on
	// has never moved; the engine knows it is raining, set_rain having written the strength,
	// and nothing in the picture used it.
	//
	// No texture for it: the normal map is already bound and already sampled, so reading it
	// twice more - small, quick, and the second against the first - gives a dimpled surface
	// for two fetches. Nothing weights it by sea state either, though a rough sea does
	// drown it: a small perturbation added to an already steep normal changes little, which
	// is the arithmetic doing for free what a second number would have done badly.
	if (apply_depth && vWse2Rain.x > 0.0f)
	{
		// Both layers drift the way the weather is going. Before this the drift was
		// time_var * SPEED - a SCALAR, broadcast into both coordinates - so the stipple
		// always crawled along the diagonal of the texture whatever the rain was doing, and
		// the second layer crawled back along it. The rain slants downwind and the swell
		// runs downwind; the dimples the rain makes were the one thing going its own way.
		//
		// They still differ from each other, which is what keeps the pair from reading as a
		// sliding texture: different scales, and the second drifting half again as fast, so
		// it passes the first instead of locking to it.
		//
		// The water's own UV is a projection of world xy, so a direction in the world is the
		// same direction here; a scener's water mesh with its own unwrapping would drift at
		// an angle to the wind, and that is a cheaper error than carrying the world position
		// into this shader to avoid it.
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

			// What the water took out of the light on its way up to the surface. The thickness
			// is the one this block has already measured - how far the bottom lies behind the
			// surface along the view - put back into metres, and the absorption per metre is
			// solved by the engine from the same tint and visibility the underwater fog uses.
			//
			// This is the half of "under the water is darker" that the alpha above cannot do:
			// alpha mixes towards one water colour, while absorption takes the colours apart,
			// so two metres of clear water eat more red than blue and the bottom turns.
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


#if defined(SHADER_MODEL_3)
		if (bWaterFoam)
		{
			// Surf at the water's edge, and the shape of it comes from the quantity the
			// waterline is already drawn with: how much water stands in front of the pixel.
			// Where the surf ends is a setting in metres, because how wide that comes out
			// on screen belongs to the scene - the same half metre is a stride on a steep
			// bank and a dozen paces on a shelving beach.
			//
			// Read as wet * (1 - wet) it is a RING: zero at the very edge, a peak a few
			// centimetres in, zero again in deeper water. Three things follow from that one
			// shape. The polygon edge of the water mesh cannot show through the foam,
			// because the foam has faded before the mesh ends. The band follows the real
			// waterline at pixel resolution instead of the saw tooth of a vertex band. And
			// whatever stands IN the water - a hull, a post, a twig - sits at the outer
			// zero of the ring rather than at its peak, because the water in front of it is
			// not shallow but absent, so it gets a hand's width of foam at its own
			// waterline instead of a white outline of itself.
			// Against the water where it actually is, crest and trough included, so the surf
			// runs up the beach and back with the swell instead of sitting on a line of
			// constant depth. In.Depth.x is the resting surface, which is what the fade above
			// needs; Tex0.z is how far the wave has moved it since.
			//
			// And turned upright before it is read. What the depth pass gives is the water
			// standing along the VIEW RAY, so lying the camera down crosses more of it for
			// the same depth: without the cosine between the eye and the surface the band
			// widens and slides as the camera moves, which is the same camera dependence
			// that once had the occlusion band crawling over the terrain.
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
			float2 foam_fine = tex2D(NormalTextureSampler, In.Tex0 * WATER_FOAM_NOISE_SCALE
				- time_var * WATER_FOAM_NOISE_SPEED).ag;
			float2 foam_broad = tex2D(NormalTextureSampler, In.Tex0 * (WATER_FOAM_NOISE_SCALE * 0.27f)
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

			// And the tile, read in SHORE space rather than in world space. Across the band
			// the coordinate is the ring itself, so a painted strip of surf lies over it
			// exactly once however wide the band is set - in world space a wide band showed
			// the strip twice, one behind the other. Along the shore it is the distance the
			// engine's baked direction gives, so a texture with a grain runs WITH the
			// water's edge instead of arriving at whatever angle the coast happens to run.
			float foam_tile = tex2D(FoamTextureSampler,
				float2(In.Tex0.w + time_var * WATER_FOAM_NOISE_SPEED, wet)).a;

			float foam = smoothstep(0.15f, 0.75f, foam_edge) * saturate(foam_tile * 1.6f) * vWse2Foam.y;

			// Foam is water full of air, a white surface scattering back everything that
			// falls on it: the sun, the sky and the ambient. The water beside it returns a
			// few percent of the sky and nothing else, which is the whole of why foam is
			// lighter than water. None of the three is a number chosen by hand, and at
			// night they are dark together.
			float3 foam_color = vAmbientColor.rgb + vSkyLightColor.rgb + In.LightDif.rgb;

			if (bWaterFoamDebug)
			{
				Output.RGBColor.rgb = foam;
				Output.RGBColor.a = 1.0f;
			}
			else
			{
				Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, foam_color, foam);
				// The foam is opaque where it is white, or the fade would hand the bottom
				// back through it. Safe at the edge now: the ring is already zero there.
				Output.RGBColor.a = max(Output.RGBColor.a, foam);
			}
		}
#endif
	}

	
#if defined(SHADER_MODEL_3)
	// The sun on the water, written from the term the author left commented out just here.
	// Nothing had to be carried in for it: In.LightDir_Alpha.xyz is already the sun in
	// tangent space, In.LightDif is already its colour times the vertex colour, and vView
	// and the rippled normal were computed for the fresnel a few lines up.
	//
	// Two departures from that commented line. It multiplied the highlight by tex, the
	// reflection of the scene, which tints the sun with whatever happens to be mirrored
	// there; the sun reflects as the sun. And it widened the normal by hand with
	// normalize(normal + float3(normal.xy, 0)), which is a way to spread the lobe - the
	// exponent says that more honestly.
	//
	// No strength of its own, and that is the point rather than an omission. Water
	// reflects about two percent head on and all of it at a grazing angle, which is
	// exactly what the fresnel above already computes, so the brightness is sun colour
	// times lobe times fresnel and there is no number left to pick wrongly. Looking down
	// into a lake the glint is faint; looking along it into a low sun it is as bright as
	// the sun, which is what it looks like.
	//
	// It needs no night or indoor case either: In.LightDif carries vSunColor, which the
	// engine makes black indoors and dark at night, so the term puts itself out.
	if (bWaterSunGlint)
	{
		// The exact direction, not the one interpolated from the vertices - see ViewOffset.
		float3 exact_view = normalize(In.ViewOffset.xyz);
		float3 half_vector = normalize(In.LightDir_Alpha.xyz + exact_view);

		// And whether the sun is reaching this water at all. Nothing else in ps_main_water
		// ever asked - GetSunAmount had no occurrence in it and the sun arrives only as
		// In.LightDif, which is vSunColor with no shadow term - so a lake went on carrying
		// the sun's path with a wall standing squarely in front of it.
		//
		// Only the glint is shadowed, not the water. What the surface mirrors is the sky,
		// and a lake in the shade of a wall still mirrors it; the sun is the one thing on
		// this surface that an occluder can take away.
		//
		// The texel position is worked out here rather than interpolated, the way
		// STANDART_SHADOW_TEXEL_POS already does for the same reason.
		float sun_amount = 1.0f;

		if (PcfMode != PCF_NONE)
			sun_amount = GetSunAmount(PcfMode, float4(In.Depth.yzw, 1.0f), In.Depth.yz * fShadowMapSize);

		float3 glint = In.LightDif.rgb
			* (pow(saturate(dot(normal, half_vector)), WATER_GLINT_POWER) * fresnel * sun_amount);

		if (bWaterSunGlintDebug)
		{
			// Opaque, or the blend would hand back the scene behind the water and the
			// question would be just as open as before.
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
technique watermap
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE ps_main_water(false, true, false);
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
		PixelShader = compile PS_PROFILE ps_main_water(false, true, true);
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
#if defined(SHADER_MODEL_3)
// The shadowed counterparts. The engine picks these by name whenever the context casts sun
// shadows, with no flag on the shader record and no engine change: rglTechnique looks for
// _SHDW and _SHDWNVIDIA beside every technique and falls back to the plain one when they
// are absent, which is exactly what the shader model 2 build and a module's own effect do.
technique watermap_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water();
		PixelShader = compile PS_PROFILE ps_main_water(false, true, false, PCF_DEFAULT);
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
		PixelShader = compile PS_PROFILE ps_main_water(false, true, true, PCF_DEFAULT);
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

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef SKYBOX_SHADERS
PS_OUTPUT ps_skybox_shading(VS_OUTPUT_FONT In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor *= tex2D(MeshTextureSampler, In.Tex0);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

PS_OUTPUT ps_skybox_shading_new(uniform bool use_hdr, VS_OUTPUT_FONT In) 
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
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VS_OUTPUT_FONT vs_skybox(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_FONT Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Pos.z = Out.Pos.w;

	float3 P = vPosition; //position in view space

	Out.Tex0 = tc;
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
#if defined (SHADER_MODEL_3)
	float4 point_lights = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
	point_lights = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	diffuse_light += point_lights;
#else
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
#endif
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

#if defined (SHADER_MODEL_3)
	// The lamps alone. Most of what stands in a tavern is drawn by this technique, not
	// by the bump ones, so without this the debug view misses the meshes the question
	// is about. The albedo still multiplies this in the pixel shader, which the vertex
	// side cannot prevent and which does not hide where the light falls; the sun needs
	// no zeroing indoors, its diffuse being black there.
	if (bStaticMeshPointLightsDebug)
		Out.Color = float4(point_lights.rgb, 1.0f);
#endif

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
#if defined (SHADER_MODEL_3)
	float4 point_lights = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
	point_lights = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	diffuse_light += point_lights;
#else
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
#endif
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

#if defined (SHADER_MODEL_3)
	// The lamps alone. Most of what stands in a tavern is drawn by this technique, not
	// by the bump ones, so without this the debug view misses the meshes the question
	// is about. The albedo still multiplies this in the pixel shader, which the vertex
	// side cannot prevent and which does not hide where the light falls; the sun needs
	// no zeroing indoors, its diffuse being black there.
	if (bStaticMeshPointLightsDebug)
		Out.Color = float4(point_lights.rgb, 1.0f);
#endif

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
	// The alpha goes through either way: dot3_multitex reads it as the mesh's own
	// opacity, so the attenuation cannot live there. It rides in the length of the
	// direction instead, which the pixel shader dots without normalizing it first, so
	// the two come to the same thing.
	Out.PointLightDir.a = vPointLightDir.a;

#if defined (SHADER_MODEL_3)
	if (bStaticMeshPointLights && iLightPointCount > 0)
	{
		const int light_index = iLightIndices[0];
		float3 point_to_light = vLightPosDir[light_index] - vWorldPos.xyz;
		float LD = dot(point_to_light, point_to_light);
		float atten = saturate(1.0f / LD) * point_light_window(LD, vLightRangeSqInv[light_index]);

		// Tangent space, like SunLightDir above, because that is the space the normal read
		// out of the map lives in. The baked channel is not transformed at all, which is
		// why a baked lamp has never agreed with the bumps it was supposed to be lighting.
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light)) * atten;
	}
	else
#endif
	{
		Out.PointLightDir.xyz = 2.0f * vPointLightDir.rgb - 1.0f;
	}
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
	
#if defined (SHADER_MODEL_3)
	float3 lamp_term = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
		lamp_term = (saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR).rgb;
		total_light.rgb += lamp_term;
#else
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
#endif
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

#if defined (SHADER_MODEL_3)
	// After the fog on purpose: the question is how much lamp this surface catches, and
	// the air in front of it is not part of the answer.
	if (bStaticMeshPointLightsDebug)
		Output.RGBColor.rgb = lamp_term;
#endif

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
#if defined (SHADER_MODEL_3)
	float3 lamp_term = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
		lamp_term = (saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR).rgb;
		total_light.rgb += lamp_term;
#else
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
#endif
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

#if defined (SHADER_MODEL_3)
	// After the fog on purpose: the question is how much lamp this surface catches, and
	// the air in front of it is not part of the answer.
	if (bStaticMeshPointLightsDebug)
		Output.RGBColor.rgb = lamp_term;
#endif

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
#if defined (SHADER_MODEL_3)
	float3 lamp_term = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
		lamp_term = (saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR).rgb;
		total_light.rgb += lamp_term;
#else
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * BUMP_POINT_LIGHT_COLOR;
#endif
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

#if defined (SHADER_MODEL_3)
	// After the fog on purpose: the question is how much lamp this surface catches, and
	// the air in front of it is not part of the answer.
	if (bStaticMeshPointLightsDebug)
		Output.RGBColor.rgb = lamp_term;
#endif

	return Output;
}

VertexShader vs_main_bump_compiled_PCF_NONE = compile VS_PROFILE vs_main_bump(PCF_NONE);
VertexShader vs_main_bump_compiled_PCF_DEFAULT = compile VS_PROFILE vs_main_bump(PCF_DEFAULT);
VertexShader vs_main_bump_compiled_PCF_NVIDIA = compile VS_PROFILE_EXT vs_main_bump(PCF_NVIDIA);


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
	// Which way this surface reflects, in world space. The sphere map coordinate beside it
	// is built in view space, which is why the stock reflection never moves when a blade
	// is turned: it does not know where anything is. This does, and it is worked out in
	// the vertex shader because the direction varies smoothly and the camera is a uniform.
	//
	// And the cosine between the normal and the view in w, for the Fresnel of the mirror
	// path. It costs nothing: the register was a float3 with its fourth component idle.
	float4 WorldReflect         : TEXCOORD5;
	// What the lamps put on this surface, kept apart from vSpecular because the pixel
	// shader multiplies that one by the SUN's shadow term. A torch lights precisely what
	// the sun does not reach, so riding along there meant being darkened by the absence of
	// the very thing the lamp is standing in for - measured, and the symptom was a test
	// colour that appeared in moonlight and nowhere near the flame.
	//
	// A register of its own rather than three spare components scattered over two others:
	// this structure stands at eight of the ten inputs, which is room this family has and
	// the standard one does not, and an rgb split across TEXCOORD3.zw and TEXCOORD4.w would
	// be unreadable for no saving that matters here.
	float3 LampSpecular         : TEXCOORD6;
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
#if defined (SHADER_MODEL_3)
	// The lamps, which this family has never had: its highlight is worked out from the sun
	// alone, and indoors the engine paints the sun black, so a blade among torches took
	// their light in its diffuse half - that half has always summed them - and reflected
	// none of it. The function is the one two other families already call from their vertex
	// shaders, and exclude_0 is false here because there is no per pixel path for the
	// strongest lamp in this family to double.
	//
	// Not added into vSpecular, and not multiplied by the vertex colour: see LampSpecular.
	Out.LampSpecular = calculate_point_lights_specular(vWorldPos.xyz, vWorldN, relative_cam_pos, false).rgb
		* fWeaponLampSpecular;
#endif

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
#if defined (SHADER_MODEL_3)
	float4 point_lights = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
	point_lights = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	diffuse_light += point_lights;
#else
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
#endif
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

#if defined (SHADER_MODEL_3)
	// The lamps alone. Most of what stands in a tavern is drawn by this technique, not
	// by the bump ones, so without this the debug view misses the meshes the question
	// is about. The albedo still multiplies this in the pixel shader, which the vertex
	// side cannot prevent and which does not hide where the light falls; the sun needs
	// no zeroing indoors, its diffuse being black there.
	if (bStaticMeshPointLightsDebug)
		Out.Color = float4(point_lights.rgb, 1.0f);
#endif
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
#if defined (SHADER_MODEL_3)
	// The lamps, which this family has never had: its highlight is worked out from the sun
	// alone, and indoors the engine paints the sun black, so a blade among torches took
	// their light in its diffuse half - that half has always summed them - and reflected
	// none of it. The function is the one two other families already call from their vertex
	// shaders, and exclude_0 is false here because there is no per pixel path for the
	// strongest lamp in this family to double.
	//
	// Not added into vSpecular, and not multiplied by the vertex colour: see LampSpecular.
	Out.LampSpecular = calculate_point_lights_specular(vWorldPos.xyz, vWorldN, relative_cam_pos, false).rgb
		* fWeaponLampSpecular;
#endif

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	float4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
#if defined (SHADER_MODEL_3)
	float4 point_lights = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
	point_lights = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	diffuse_light += point_lights;
#else
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
#endif
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

#if defined (SHADER_MODEL_3)
	// The lamps alone. Most of what stands in a tavern is drawn by this technique, not
	// by the bump ones, so without this the debug view misses the meshes the question
	// is about. The albedo still multiplies this in the pixel shader, which the vertex
	// side cannot prevent and which does not hide where the light falls; the sun needs
	// no zeroing indoors, its diffuse being black there.
	if (bStaticMeshPointLightsDebug)
		Out.Color = float4(point_lights.rgb, 1.0f);
#endif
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

// The environment term, with the light that reaches the blade on one side and the mirror on
// the other. Written as a macro because the two shaders that need it compute specTexture
// differently - one a colour, one a scalar - and because the shader model 2 build has to come
// out of the compiler byte for byte as it did before.
// And the other half of the same statement: the diffuse term gives up exactly the share the
// mirror takes. Without this the blade carried its whole scattered colour AND a reflection on
// top of it, which in daylight is 0.6 plus 0.4 times a sky of nearly one - white, flat, and
// with the structure that was the entire point buried under the clipping. Metals scatter
// little and reflect much; retail hid the contradiction by attenuating the reflection into
// nothing, and the honest form is to let it take its share rather than to add it.
#if defined (SHADER_MODEL_3)
	#define ENVMAP_TAKE_THE_REFLECTED_SHARE(colour) colour *= 1.0f - mirrorFresnel * mirrorAmount
#else
	#define ENVMAP_TAKE_THE_REFLECTED_SHARE(colour)
#endif

#if defined (SHADER_MODEL_3)
	#define ENVMAP_REFLECTION(litByTheBlade) \
		(lerp((litByTheBlade).rgb * In.Color.rgb * specTexture, mirrorTerm, mirrorAmount) * envColor.rgb)
#else
	#define ENVMAP_REFLECTION(litByTheBlade) \
		((litByTheBlade) * (In.Color.rgb * envColor.rgb * specTexture))
#endif

PS_OUTPUT ps_envmap_specular(VS_OUTPUT_ENVMAP_SPECULAR In, uniform const int PcfMode)
{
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
	// What the environment term is worth as a reflection rather than as a picture lit by the
	// blade, and how much of that the key asks for. Both nothing without a cube.
	float3 mirrorTerm = 0.0f;
	// The same Fresnel kept on its own, because it is a SHARE: what a surface reflects it
	// does not also scatter, and the diffuse half has to give exactly that much up.
	float3 mirrorFresnel = 0.0f;
	float mirrorAmount = 0.0f;

	// The place this blade is actually in, instead of the village painted on the sphere map.
	// Began as a multiplier on that picture, which was the right bargain while there was one
	// probe in the middle of the scene - the picture was a place, ours was an average of the
	// whole map, and trading the first for the second was no trade. With a probe near the
	// camera, and one in every room since interiors began baking, what the cube holds IS
	// where the owner of the blade stands, and the painted village has nothing left to say.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		// The picture's own average, which is its coarsest mip: the stock texture is 256
		// square with a full chain to one by one, and level fifteen clamps to the smallest
		// level whatever size a module uses. It needs the mip filter on -
		// iEnvironmentMapMipFilter, linear by default - and with it off this reads the texel
		// itself, which is the modulation this replaced rather than anything broken.
		float3 pictureLevel = tex2Dlod(EnvTextureSampler, float4(In.Tex0.zw, 0.0f, 15.0f)).rgb;

		envColor = mirror_the_place(envColor, pictureLevel, In.WorldReflect.xyz);

		// And then what it is worth. Retail multiplies this term by In.Color - the diffuse
		// light on the blade - and by the sun that reaches it, which attenuates a reflection
		// about twentyfold. That was protection and not physics: earthenvmap is a photograph
		// of a sunny day, and without the attenuation a blade would have blazed at midnight
		// and in a cellar. The cube is baked from THIS scene: it is dark at night by itself,
		// it holds the room indoors and the murk under water. So the protection became a
		// second subtraction of the same thing, and this key undoes it.
		//
		// In its place, Schlick with the specular map as F0 - which is what a metal's
		// reflectance is - rising to one at grazing angles as every surface does. The cosine
		// arrives in the w of the reflection vector, free.
		mirrorFresnel = specTexture + (1.0f - specTexture) * pow(1.0f - saturate(In.WorldReflect.w), 5.0f);
		// And in absolute radiance rather than in the picture's level. The level match above
		// exists so that a module's weapons carry exactly as much light as before; here the
		// whole point is that a mirror is as bright as what it mirrors, so the match is
		// divided back out. The cube's own mean is uniform, so only the divide by the
		// picture's level is left per pixel.
		float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;

		mirrorTerm = mirrorFresnel * (dot(cubeMean, 1.0f / 3.0f) / max(dot(pictureLevel, 1.0f / 3.0f), 0.0001f));
		mirrorAmount = saturate(fSkyReflectionMirror);
		// And in the blade's own colour, which is what makes it steel rather than glass. A
		// metal has no diffuse term at all: what it shows IS its reflection, tinted by its
		// own reflectance, and the painted texture on a weapon is the artist's drawing of
		// exactly that. Laying a neutral sky over it instead takes the share out of the
		// drawing and hands back a milky surface with no steel left in it - which is what
		// the first version did and what it was reported as.
		//
		// With this the texture survives at full strength on both sides of the exchange -
		// texColor * (vcol * (1 - F) + cube * F) - and the reflection changes only how
		// bright the blade is and what colour: sky blue turned one way, earth turned the
		// other.
		mirrorTerm *= texColor.rgb;
	}

	// And then the air, at its own strength, because what is in envColor is the reflection
	// itself and not a multiplier on one. A blade under water shows the murk rather than a
	// village cooled by it; a blade in thick haze shows the haze. Note it is NOT divided by
	// the cube's average the way fog_the_mirror divides it for armour: there the cube
	// multiplies a highlight and the fog has to arrive in that same scale, here the mirror
	// holds a picture and the fog is a picture too.
	//
	// Outside the test above on purpose: the fog is worth having even in the frame after a
	// device reset, where the cube is gone and its strength is zero.
	envColor = lerp(envColor, vWse2SkyFog.rgb, vWse2SkyFog.a);

	// Whether the mirror reaches the blade at all, which cannot be settled by looking at a
	// weapon in the frame. The term is worth a few per cent of a lit pixel: envColor carries
	// the average of the picture it replaced, about 0.17, and it is multiplied by a specular
	// map that reads 0.2 to 0.5 over a blade and by the light on it. So here everything else
	// goes black and what is left is envColor itself - at fSkyReflection zero the painted
	// village, at one the place its owner is standing in, and beside each other those two
	// are not subtle. Also the only way to see that the reflection TURNS with the weapon,
	// the sphere map it replaced having been glued to the screen.
	//
	// The quantity rather than the difference, unlike the ambient's view next door, and for
	// the same reason: here the quantity IS a picture, and whether it is the right picture is
	// the whole question. For looking, not for playing.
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
	// What the environment term is worth as a reflection rather than as a picture lit by the
	// blade, and how much of that the key asks for. Both nothing without a cube.
	float3 mirrorTerm = 0.0f;
	// The same Fresnel kept on its own, because it is a SHARE: what a surface reflects it
	// does not also scatter, and the diffuse half has to give exactly that much up.
	float3 mirrorFresnel = 0.0f;
	float mirrorAmount = 0.0f;

	// The place this blade is actually in, instead of the village painted on the sphere map.
	// Began as a multiplier on that picture, which was the right bargain while there was one
	// probe in the middle of the scene - the picture was a place, ours was an average of the
	// whole map, and trading the first for the second was no trade. With a probe near the
	// camera, and one in every room since interiors began baking, what the cube holds IS
	// where the owner of the blade stands, and the painted village has nothing left to say.
	if (vWse2SkyCube[9].w > 0.0f)
	{
		// The picture's own average, which is its coarsest mip: the stock texture is 256
		// square with a full chain to one by one, and level fifteen clamps to the smallest
		// level whatever size a module uses. It needs the mip filter on -
		// iEnvironmentMapMipFilter, linear by default - and with it off this reads the texel
		// itself, which is the modulation this replaced rather than anything broken.
		float3 pictureLevel = tex2Dlod(EnvTextureSampler, float4(In.Tex0.zw, 0.0f, 15.0f)).rgb;

		envColor = mirror_the_place(envColor, pictureLevel, In.WorldReflect.xyz);

		// And then what it is worth. Retail multiplies this term by In.Color - the diffuse
		// light on the blade - and by the sun that reaches it, which attenuates a reflection
		// about twentyfold. That was protection and not physics: earthenvmap is a photograph
		// of a sunny day, and without the attenuation a blade would have blazed at midnight
		// and in a cellar. The cube is baked from THIS scene: it is dark at night by itself,
		// it holds the room indoors and the murk under water. So the protection became a
		// second subtraction of the same thing, and this key undoes it.
		//
		// In its place, Schlick with the specular map as F0 - which is what a metal's
		// reflectance is - rising to one at grazing angles as every surface does. The cosine
		// arrives in the w of the reflection vector, free.
		mirrorFresnel = specTexture + (1.0f - specTexture) * pow(1.0f - saturate(In.WorldReflect.w), 5.0f);
		// And in absolute radiance rather than in the picture's level. The level match above
		// exists so that a module's weapons carry exactly as much light as before; here the
		// whole point is that a mirror is as bright as what it mirrors, so the match is
		// divided back out. The cube's own mean is uniform, so only the divide by the
		// picture's level is left per pixel.
		float3 cubeMean = 1.0f / vWse2SkyCube[9].xyz;

		mirrorTerm = mirrorFresnel * (dot(cubeMean, 1.0f / 3.0f) / max(dot(pictureLevel, 1.0f / 3.0f), 0.0001f));
		mirrorAmount = saturate(fSkyReflectionMirror);
	}

	// And then the air, at its own strength, because what is in envColor is the reflection
	// itself and not a multiplier on one. A blade under water shows the murk rather than a
	// village cooled by it; a blade in thick haze shows the haze. Note it is NOT divided by
	// the cube's average the way fog_the_mirror divides it for armour: there the cube
	// multiplies a highlight and the fog has to arrive in that same scale, here the mirror
	// holds a picture and the fog is a picture too.
	//
	// Outside the test above on purpose: the fog is worth having even in the frame after a
	// device reset, where the cube is gone and its strength is zero.
	envColor = lerp(envColor, vWse2SkyFog.rgb, vWse2SkyFog.a);

	// Whether the mirror reaches the blade at all, which cannot be settled by looking at a
	// weapon in the frame. The term is worth a few per cent of a lit pixel: envColor carries
	// the average of the picture it replaced, about 0.17, and it is multiplied by a specular
	// map that reads 0.2 to 0.5 over a blade and by the light on it. So here everything else
	// goes black and what is left is envColor itself - at fSkyReflection zero the painted
	// village, at one the place its owner is standing in, and beside each other those two
	// are not subtle. Also the only way to see that the reflection TURNS with the weapon,
	// the sphere map it replaced having been glued to the screen.
	//
	// The quantity rather than the difference, unlike the ambient's view next door, and for
	// the same reason: here the quantity IS a picture, and whether it is the right picture is
	// the whole question. For looking, not for playing.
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
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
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
	// reserved for them. Ten of ten input registers are in use after this, counting Fog,
	// which is not a dedicated register under ps_3_0.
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
	// Three, not four: ViewDir has TEXCOORD4 in this variant. Ten of ten input registers
	// are in use after this, counting Fog.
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
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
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
	// zw carry the world normal's x and y, and SunLightDir's w its z. The sky cube is a
	// function of a world direction, and every vector in this struct is tangent space, so
	// the normal has to be sent - and these are the last three free components of a
	// struct that is at ten interpolators of ten.
	//
	// Widening Tex0 is the one packing here whose misses the compiler cannot catch: a
	// tex2D of a float4 truncates to xy silently. So every read of Tex0 in this family
	// spells out .xy, and a new one must too.
	float4 Tex0					: TEXCOORD0;
	float4 SunLightDir			: TEXCOORD1;	// w: the world normal, z
#else
	float2 Tex0					: TEXCOORD0;
	float3 SunLightDir			: TEXCOORD1;
#endif
#if defined (SHADER_MODEL_3)
	// w carries one third of the bind pose position for the blood decals. Three
	// registers were each holding a float3 in a float4, so the position needed no
	// register of its own - this struct is at ten interpolators of ten.
	float4 SkyLightDir			: TEXCOORD2;
#else
	float3 SkyLightDir			: TEXCOORD2;
#endif
	#ifndef USE_LIGHTING_PASS 
	float4 PointLightDir		: TEXCOORD3;
	#endif
#if defined (SHADER_MODEL_3)
	// The world position, and in w the sun's depth. Shader model 2 carries the whole
	// shadow coordinate here, which is all this register was ever for; the lookup half of
	// it is a uniform matrix times this position and the pixel shader works that out
	// itself, which is what frees the other three components. The depth half stays - see
	// standart_shadow_coord, where the measurement is.
	float4 WorldPos				: TEXCOORD4;
#else
	float4 ShadowTexCoord		: TEXCOORD4;
#endif
#if defined (SHADER_MODEL_3)
	// The specular of the point lights, which under shader model 2 has to ride inside
	// ShadowTexCoord and is therefore only available where that is free, indoors.
	float4 PointLightSpecular	: TEXCOORD5;	// w: the bind pose position, y
#else
	float2 ShadowTexelPos		: TEXCOORD5;
#endif
#if defined (SHADER_MODEL_3)
	float4 ViewDir				: TEXCOORD6;	// w: the bind pose position, z
#else
	float3 ViewDir				: TEXCOORD6;
#endif
};

VS_OUTPUT_STANDART vs_main_standart (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, 
										float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, 
										float4 vVertexColor : COLOR0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_STANDART, Out);
	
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

#if defined (SHADER_MODEL_3)
	// The bind pose position, split across the three interpolators that were each
	// carrying a float3 in a float4. vPosition is that position already: it is what
	// skinning_deform consumes above, so nothing has to be computed or sent for it.
	Out.SkyLightDir.w = vPosition.x;
	Out.PointLightSpecular.w = vPosition.y;
	Out.ViewDir.w = vPosition.z;

	// And the world normal, for the sky cube. The vertex normal, not the mapped one:
	// rebuilding a tangent basis in the pixel shader would cost three interpolators that
	// do not exist, and the hemisphere this ends up multiplying still carries the bump.
	Out.Tex0.zw = vWorldN.xy;
	Out.SunLightDir.w = vWorldN.z;
#endif

	if(use_bumpmap)
	{
		float3 vWorld_binormal = normalize(mul((float3x3)matWorld, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vObjectT));
		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		// Pinned to straight up by the author, marked STR_TEMP, and left that way: it is
		// what makes the ambient here the same on every side of an object. Every other
		// shader in this file uses the direction the engine actually sends.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, float3(0,0,1));
#else
		Out.SkyLightDir = mul(TBNMatrix, float3(0,0,1)); //STR_TEMP!?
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
#if defined (SHADER_MODEL_3)
		// Its own slot, so it is written whatever the shadow mode. Outdoors this used
		// to be dropped because ShadowTexCoord was carrying real shadow coordinates,
		// which is why a fire throws no highlight there today.
		Out.PointLightSpecular.xyz = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true).rgb;
#else
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
#endif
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
		Out.SkyLightDir = calculate_point_lights_specular(vWorldPos, vWorldN, Out.ViewDir, false);
		#endif
	}
	Out.VertexColor.a *= vMaterialColor.a;

	

#if defined (SHADER_MODEL_3)
	// The world position, which the pixel shader turns into the sun's lookup when it wants
	// it. Written whatever the shadow mode, because more than the sun asks for it. The
	// sun's depth rides in w: see standart_shadow_coord for why that half stays here.
	Out.WorldPos.xyz = vWorldPos.xyz;

	{
		float4 sunPos = mul(matSunViewProj, vWorldPos);

		Out.WorldPos.w = sunPos.z / sunPos.w;
	}
#else
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
#endif
	
	//apply fog
	float3 P = mul(matWorldView, vObjectPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
		
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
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

#if defined (SHADER_MODEL_3)
	// The bind pose position, split across the three interpolators that were each
	// carrying a float3 in a float4. vPosition is that position already: it is what
	// skinning_deform consumes above, so nothing has to be computed or sent for it.
	Out.SkyLightDir.w = vPosition.x;
	Out.PointLightSpecular.w = vPosition.y;
	Out.ViewDir.w = vPosition.z;

	// And the world normal, for the sky cube. The vertex normal, not the mapped one:
	// rebuilding a tangent basis in the pixel shader would cost three interpolators that
	// do not exist, and the hemisphere this ends up multiplying still carries the bump.
	Out.Tex0.zw = vWorldN.xy;
	Out.SunLightDir.w = vWorldN.z;
#endif

	if(use_bumpmap)
	{
		float3 vWorld_binormal = normalize(mul((float3x3)matWorldOfInstance, vObjectB));
		float3 vWorld_tangent  = normalize(mul((float3x3)matWorldOfInstance, vObjectT));
		float3x3 TBNMatrix = float3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		// Pinned to straight up by the author, marked STR_TEMP, and left that way: it is
		// what makes the ambient here the same on every side of an object. Every other
		// shader in this file uses the direction the engine actually sends.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, float3(0,0,1));
#else
		Out.SkyLightDir = mul(TBNMatrix, float3(0,0,1)); //STR_TEMP!?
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
#if defined (SHADER_MODEL_3)
		// Its own slot, so it is written whatever the shadow mode. Outdoors this used
		// to be dropped because ShadowTexCoord was carrying real shadow coordinates,
		// which is why a fire throws no highlight there today.
		Out.PointLightSpecular.xyz = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true).rgb;
#else
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
#endif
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
		Out.SkyLightDir = calculate_point_lights_specular(vWorldPos, vWorldN, Out.ViewDir, false);
		#endif
	}

	Out.VertexColor.a *= vMaterialColor.a;
	

#if defined (SHADER_MODEL_3)
	// The world position, which the pixel shader turns into the sun's lookup when it wants
	// it. Written whatever the shadow mode, because more than the sun asks for it. The
	// sun's depth rides in w: see standart_shadow_coord for why that half stays here.
	Out.WorldPos.xyz = vWorldPos.xyz;

	{
		float4 sunPos = mul(matSunViewProj, vWorldPos);

		Out.WorldPos.w = sunPos.z / sunPos.w;
	}
#else
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
		//shadow mapping variables end
	}
#endif
	
	//apply fog
	float3 P = mul(matView, vWorldPos); //position in view space
	float d = length(P);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
	#endif
	return Out;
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
		normal = In.SunLightDir.xyz;
	}
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		// Once, into a local: under shader model 3 this is a transform rather than a read
		// from an interpolator, and both of the branches below ask for it.
		float4 shadow_coord = STANDART_SHADOW_COORD(In);

		if((PcfMode == PCF_NVIDIA) || HAVE_ROOM_FOR(ps2x))	//shadows keep a little ambient instead of going to black
			sun_amount = 0.05f + GetSunAmount(PcfMode, shadow_coord, STANDART_SHADOW_TEXEL_POS(In, shadow_coord));
		else
			sun_amount = GetSunAmount(PcfMode, shadow_coord, STANDART_SHADOW_TEXEL_POS(In, shadow_coord));
	}
		
	//define ambient term:
	const int ambientTermType = ( terrain_color_ambient && (HAVE_ROOM_FOR(ps2x) || !use_specularfactor) ) ? 1 : 0;
	const float3 DirToSky = use_bumpmap ? In.SkyLightDir : float3(0.0f, 0.0f, 1.0f);
	// The same space the sun term below works in: tangent space when there is a normal
	// map, world space when the interpolated normal is used as it is.
	const float3 DirToSun = use_bumpmap ? In.SunLightDir.xyz : -vSunDir;
	const float3 worldNormal = STANDART_WORLD_NORMAL(In, use_bumpmap);
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, DirToSun, worldNormal);
	
	
	float3 aniso_specular = 0;
	if(use_aniso) {
		if(!ps2x){
			GIVE_ERROR_HERE;
		}
		float3 direction = float3(0,1,0);
		aniso_specular  = calculate_hair_specular(normal, direction, ((use_bumpmap) ?  In.SunLightDir.xyz : -vSunDir), In.ViewDir, In.Tex0.xy, vSunColor.rgb);
	}
		
	if( use_bumpmap) 
	{
		total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + aniso_specular) * sun_amount * vSunColor;
	
		if(HAVE_ROOM_FOR(ps2x) || !use_specularfactor) {
			total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		if(HAVE_ROOM_FOR(ps2x) || !use_specularfactor || (PcfMode == PCF_NONE))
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
	// Declared out here so the debug view at the end of the shader can reach it. Zero on a
	// surface with no specular term at all, which is the right answer for that surface.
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
		
#if defined (SHADER_MODEL_3)
		// Schlick's approximation, and the fifth power is the whole shape of it. Taken
		// against the normal rather than the half vector: that is one dot product for the
		// pixel instead of one per light, it applies to the point lights below for free,
		// and at this strength the difference between the two is not visible.
		//
		// Folded into specColor before either light uses it, so there is one of these per
		// pixel however many lights the surface ends up catching.
		if (bSpecularFresnel)
		{
			float grazing = 1.0f - saturate(dot(normalize(In.ViewDir.xyz), normal));

			specColor *= lerp(1.0f, SPECULAR_FRESNEL_MAX, pow(grazing, 5.0f));
		}
#endif

		float4 sun_specColor = specColor * vSunColor * sun_amount;
		
		//sun specular
		float3 vHalf = normalize( In.ViewDir + ((use_bumpmap) ?  In.SunLightDir.xyz : -vSunDir) );
		fSpecular = sun_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
		if(HAVE_ROOM_FOR(PcfMode != PCF_DEFAULT))
		{
			fSpecular *= In.VertexColor;
		}

#if defined (SHADER_MODEL_3)
		// The sky, reflected rather than only scattered. Direction and tangent space
		// transform are already here - SkyLightDir is the interpolator the directional
		// ambient revived - so no input and no uniform are added for this.
		//
		// Where there is no normal map that slot carries the point lights' specular
		// instead, so the world space direction is taken there, exactly as the sun term
		// above does with vSunDir.
		//
		// Not multiplied by sun_amount, and that is deliberate: a wall in the sun's shadow
		// still faces the sky. The sky's diffuse term above is treated the same way.
		// Added after the vertex colour rather than before it, beside the lamps, because
		// it is not the sun.
		if (bSkyLightSpecular)
		{
			float3 vSkyHalf = normalize( In.ViewDir + ((use_bumpmap) ? In.SkyLightDir : -vSkyLightDir) );

			// And broadening a lobe has to DIM it, which is the half that was missing.
			// A Blinn lobe's normalisation is (n + 8) / 8pi, so replacing the material's
			// exponent n with n * fSkySpecularPower spreads the highlight over a wider
			// cone while leaving its peak where it was - at the default quarter that is
			// two to four times the light the same highlight had any right to.
			//
			// Where it shows is Native's own numbers: leather (power 14, specular 9.0)
			// and mail (16, 10.0) are the same material as far as the data goes, and 363
			// of 513 materials have no specular at all, so the module distinguishes
			// "shiny" from "matte" and nothing finer. The sun's highlight hides that,
			// being a glint the width of the sun and gated by its shadow; a sky highlight
			// lies over the whole surface, so the extra light it carried read as a plastic
			// sheen on everything the artist called shiny.
			//
			// The ratio is uniform only, so it is folded into the preshader and costs
			// nothing per pixel.
			float skyPower = fMaterialPower * fSkySpecularPower;

			sky_specular = (specColor * vSkyLightColor
				* ((skyPower + 8.0f) / (fMaterialPower + 8.0f))
				* pow( saturate(dot(vSkyHalf, normal)), skyPower )).rgb;

			// And which way it is pointing, where the engine has baked the sky. The lobe
			// above says how much sky this surface catches; the cube says what that sky
			// looks like in the direction the surface actually mirrors, which is the whole
			// difference between a helmet that reads as metal and one that reads as grey
			// paint.
			//
			// This multiplies rather than adds, and the cube arrives divided by its own
			// average, so the highlight receives the same light on average as the flat sky
			// it replaces: the direction is new, the amount of light is not.
			//
			// The ambient reads the same sky as nine spherical harmonic terms instead, and
			// that is not duplication but the difference between the two questions: a dull
			// surface integrates the whole hemisphere and must not show a cloud, a mirror
			// shows one direction and must.
			if (vWse2SkyCube[9].w > 0.0f)
			{
				float3 worldView = normalize(vCameraPos.xyz - In.WorldPos.xyz);
				float3 worldReflect = reflect(-worldView, normalize(worldNormal));
				// Mirrored in x like everything that reads this cube: its addressing is
				// left handed and this world is not.
				float3 mirrored = fog_the_mirror(get_sky_cube_reflection(worldReflect, get_sky_cube_roughness()));

				// Keeping only what stands ABOVE the cube's own average was written here
				// and removed, which is worth a line so that it is not written again. It
				// was aimed at the white wash a featureless sky lays over everything the
				// module called shiny - the plastic sheen on leather - and the metal gate
				// further down fixed that at its cause instead, by asking the specular map
				// whether this texel is metal at all. On what IS metal the average is the
				// part that is right: measured on a helmet from one camera, subtracting it
				// cost the dome a fifth of its light under a near featureless sky, and a
				// featureless sky is exactly the one a steel dome should mirror as a broad
				// even sheen. It also made metal darker under an overcast sky than under a
				// broken one, which is backwards.
				sky_specular *= lerp(1.0f, mirrored, vWse2SkyCube[9].w);
			}

			// And what the surface reflected it did not scatter. The weapon mirror has
			// taken its share out of the diffuse since it was written
			// (ENVMAP_TAKE_THE_REFLECTED_SHARE) and that is the whole difference between a
			// surface that mirrors the sky and one that glows; the sky highlight was
			// adding on top of a diffuse that already had the sky's light in it, counting
			// the same light twice.
			//
			// Measured before writing this, with the camera held still over three frames:
			// at sunset the highlight supplied 46 per cent of the blue in a leather
			// shoulder. The ABSOLUTE amount was never the problem - a helmet in the same
			// frame took 2.6 times more of it - but a helmet is bright and leather is dark,
			// so the same white addition reads as steel on the one and turns the other from
			// brown to grey blue. That is what "plastic" was, and no setting of the width,
			// the energy or the contrast could reach it, because all three change how much
			// light the highlight carries and none of them changes where it comes from.
			//
			// And only where the artist drew metal, which is a decision rather than
			// physics and is worth saying why.
			//
			// The term is right as it stands: Native gives leather a specular colour of
			// 9.0, the shader scales by a tenth, and the map's own level is 0.044 - which
			// comes to a reflectance of four per cent, exactly what a dielectric has. Real
			// dark leather under a bright sky does catch a sheen like this. But the pixel
			// underneath is DARK, so four per cent of the sky is half of what the eye
			// sees, and Warband's art was drawn for an engine whose only highlight was the
			// sun's - a glint the width of the sun, gated by its shadow. Physically honest
			// and wrong for the picture is still wrong for the picture.
			//
			// The only thing in the data that separates metal from the rest is how bright
			// the specular map is, and in Native the two clusters are five times apart:
			// leather 0.044 and mail 0.054 against helmets 0.286 and plate 0.363. Measured
			// per texel rather than per material, which is better than it sounds - three
			// per cent of the leather coat's map is above a quarter, and those texels are
			// its buckles and rivets, which ARE metal and keep their reflection.
			//
			// At zero the highlight is what it was, on everything the module called shiny.
			float metal = lerp(1.0f, smoothstep(0.10f, 0.30f, specLevel), fSkySpecularMetal);

			sky_specular *= metal;

			// The share is the highlight over the light that made it: the fraction of the
			// sky this surface sent to the eye instead of scattering. Saturated because a
			// specular map bright enough to send all of it is a mirror, and a mirror has no
			// diffuse left.
			float3 skyShare = saturate(sky_specular / max(vSkyLightColor.rgb, 0.0001f));

			Output.RGBColor.rgb *= 1.0f - skyShare;
			fSpecular.rgb += sky_specular;
		}
#endif
		
		if(use_bumpmap) 
		{
#if defined (SHADER_MODEL_3)
			// No longer confined to the indoor case where ShadowTexCoord happened to be
			// free: this is the highlight a fire throws on armour outdoors, which until now
			// did not exist at all.
			fSpecular.rgb += specColor.rgb * In.PointLightSpecular.xyz;
#else
			if(PcfMode == PCF_NONE)	//add point lights' specular color for indoors
			{
				fSpecular.rgb += specColor * In.ShadowTexCoord.rgb;	//ShadowTexCoord => point lights specular! (calculate_point_lights_specular)
			}
#endif
			
			// The strongest lamp is worked out per pixel just below, and the vertex sum
			// above leaves it out for exactly that reason. So wherever that sum is added,
			// this has to run too, or the brightest of the four goes missing.
			if(HAVE_ROOM_FOR(ps2x) || (PcfMode == PCF_NONE)) {
			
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
		float3 bindPos = float3(In.SkyLightDir.w, In.PointLightSpecular.w, In.ViewDir.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);

#if defined (SHADER_MODEL_3)
	// After the fog and the gamma deliberately: the question is how much sky this
	// surface catches, and neither of those is part of the answer.
	if (bSkyLightSpecularDebug)
		Output.RGBColor.rgb = sky_specular;

	// Mid grey is a multiplier of one, so this frame shows the difference the cube makes
	// and not the ambient it makes it to. Halved rather than offset so the darkening side
	// is visible too: the cube takes light away from a surface facing away from the bright
	// half of the sky exactly as it adds it to one facing into it.
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(worldNormal) * 0.5f;
#endif

	return Output;
}


PS_OUTPUT ps_main_standart_old_good( VS_OUTPUT_STANDART In, uniform const int PcfMode, uniform const bool use_specularmap, uniform const bool use_aniso )
{
	PS_OUTPUT Output;
	
	
	float sun_amount = 1;
	if (PcfMode != PCF_NONE)
	{
		float4 shadow_coord = STANDART_SHADOW_COORD(In);

		sun_amount = 0.03f + GetSunAmount(PcfMode, shadow_coord, STANDART_SHADOW_TEXEL_POS(In, shadow_coord));
	}

	float3 normal = (2.0f * tex2D(NormalTextureSampler, In.Tex0.xy) - 1.0f);
	
	//define ambient term:
	static const int ambientTermType = 1;
	float3 DirToSky = In.SkyLightDir;
	const float3 worldNormal = STANDART_WORLD_NORMAL(In, true);
	float4 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, In.SunLightDir.xyz, worldNormal);
	
	float4 specColor = vSunColor * (vSpecularColor*0.1);
	if(use_specularmap) {
		float spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap
		specColor *= spec_tex_factor;
	}
	
	float3 vHalf = normalize(In.ViewDir + In.SunLightDir.xyz);
	float4 fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower); // saturate(dot(In.SunLightDir, normal));
	
	
	if(use_aniso) {
		float3 tangent_ = float3(0,1,0);
		fSpecular.rgb += calculate_hair_specular(normal, tangent_, In.SunLightDir.xyz, In.ViewDir, In.Tex0.xy, vSunColor.rgb);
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
		float3 bindPos = float3(In.SkyLightDir.w, In.PointLightSpecular.w, In.ViewDir.w);

		Output.RGBColor.rgb *= lerp(1.0f, vWse2BloodColor.rgb, blood_coverage(bindPos));
	}
#endif

	SHARPEN_ALPHA_TEST(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);

#if defined (SHADER_MODEL_3)
	if (bSkyAmbientCubeDebug)
		Output.RGBColor.rgb = get_sky_cube_shape(worldNormal) * 0.5f;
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

#endif //USE_PRECOMPILED_SHADER_LISTS


DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospecmap, 				true, false, true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_specmap, 				true, false, true, true,  false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_nospecmap, 				true, true,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_specmap, 					true, true,  true, true,  false, true)
                        
//high versions: 
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_nospecmap_high, 		true, true,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_specmap_high, 		true, true,  true, true , false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospecmap_high, 	true, false,  true, false, false, true)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_specmap_high, 		true, false,  true, true , false, true)
                                                                                      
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
	// than a direction: the pixel shader wants the distance as well, and a distance
	// recomputed from the interpolated vector keeps the bright spot of a torch half a metre
	// from a head inside the triangle it belongs to instead of sliding it to a corner. The
	// interior bump path works the same way and for the same reason.
	//
	// A register of its own rather than three spare .w, and it is worth saying which: this
	// takes the structure to ten input registers of ten under shader model 3, so the NEXT
	// thing that wants room here packs into the .w of viewVec, normal and tangent, all three
	// of which are still free. Shader model 2 is untouched - the field is not declared there
	// and the vertex shader writes nothing into it.
	float3 PointLightVec		: TEXCOORD5;
#endif
};

VS_OUTPUT_HAIR vs_hair_aniso (uniform const int PcfMode, VS_INPUT_HAIR In)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_HAIR, Out);

	// Hair that hangs is hair that moves. This mesh is rigid - the family is carried by the
	// head bone and skinned by nothing - so without this a running man's hair is welded to
	// his skull, and little in a frame reads as dead quite so loudly as that.
	//
	// Object space here IS head space: x across, y up, and the whole family of head meshes
	// shares it. The two numbers come off male_head, which the face generator builds every
	// head from - crown at y = 0.248, neck stub down to -0.079, so a head of 23 cm puts the
	// CHIN at about y = 0.02. Anything above that line is hair lying against the skull, and
	// the one thing it must never do is travel.
	//
	// Hence a ramp that is nought at the chin and whole only 12 cm below it, which is hair
	// hanging at the shoulder. What that comes to on the fourteen stock hairstyles:
	//
	//   man_hair_m (short)   weight 0.00 at its lowest vertex - a short cut does not move
	//   man_hair_o, _s       0.02 and 0.09 - a nape, still to the eye
	//   woman_hair_q, _s     0.24 and 0.21 - hair ending at the jaw, barely
	//   woman_hair_n, _t     1.00 at the tips, 0.18 averaged over the mesh
	//
	// The first draft of this put the line at the MOUTH and reached full strength at the
	// chin, on a guess about where the chin was. Twelve of the fourteen styles then swung at
	// full amplitude, a third of every head of hair was in motion, and it read exactly as it
	// was - hair floating over the skull, with a crown braid sliding around the head like a
	// loose lock. Only the ends may move. If this ever needs retuning, retune it against
	// male_head and not against a hairstyle.
	//
	// A ramp and not a threshold: a hard cut moves one vertex a centimetre and leaves its
	// neighbour standing, and that join is a seam. The ramp costs one instruction.
	float hang = saturate((0.02f - In.vPosition.y) * 8.0f);

	// The phase runs along the lock, so a tip trails its root rather than the whole thing
	// travelling as one board - but only JUST. Five radians per metre spreads about one
	// radian over the longest hair in the game, which is a lag and not a wave.
	//
	// That number started at twenty five, copied from the module this idea came from, and it
	// was wrong for the same reason on every braided hairstyle: a quarter of a metre of hair
	// then carries most of a full cycle, so the strand UNDULATES. Loose hair can take that -
	// it is a mass of separate strands and nobody reads a shape into it. A thick plait is one
	// stiff rope, and a stiff rope that ripples looks like rubber. Stiffness here is a
	// FREQUENCY, not an amplitude: the whole hanging length has to travel together.
	//
	// The two halves run at different rates in TIME (2.0 and 1.7) rather than in space, so
	// the sideways and the fore-and-aft swings drift through each other over about twenty
	// seconds and the motion never settles into a metronome - without costing the strand its
	// stiffness, which is what differing in space would have cost.
	float3 sway;
	sway.x = 0.0100f * sin(5.0f * In.vPosition.y + 2.0f * time_var) * hang;
	sway.y = 0.0f;
	sway.z = 0.0080f * sin(4.0f * In.vPosition.y + 1.7f * time_var) * hang;

	// Before everything, so lighting, shadow coordinates and fog all see where the hair
	// actually is. The normal is left alone on purpose: a centimetre of travel turns it by a
	// degree or two, and paying for a recomputed basis to express that would be silly.
	In.vPosition.xyz += sway * fWse2HairSway;

	Out.Pos = mul(matWorldViewProj, In.vPosition);

	float4 vWorldPos = (float4)mul(matWorld,In.vPosition);
	float3 vWorldN = normalize(mul((float3x3)matWorld, In.vNormal)); //normal in world space

	float3 P = mul(matWorldView, In.vPosition); //position in view space

	// No ripple in the texture coordinate, and this is a thing that was tried and taken out
	// rather than never considered. Sliding the texture sideways under the hair costs almost
	// nothing and reads beautifully as strands moving - on loose hair. On a BRAID it reads as
	// the weave crawling along the plait, because a braid is drawn as a band in the texture
	// and the band is what slides. Unweighted it crawled a crown braid; weighted by hang it
	// crawled a hanging plait instead, which is no better. The shader cannot tell a braid
	// from a lock, Native's own hair set is full of braids, and a trick that fails on half
	// the data is not a trick worth a third sine.
	Out.Tex0 = In.tc;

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

#if defined (SHADER_MODEL_3)
	// Slot zero, which is the brightest lamp the engine found for this mesh: it sorts them by
	// strength and writes the chosen few into iLightIndices. ONE lamp and not the sum of
	// them, because a streak is a narrow thing made by a single light - four of them summed
	// would not give four streaks but a smear with no direction in it, which is what the
	// vertex lit specular already does and why it cannot serve here.
	//
	// When the engine sent no lamps the vector is zero and the pixel shader drops the term.
	Out.PointLightVec = (iLightPointCount > 0)
		? vLightPosDir[iLightIndices[0]] - vWorldPos.xyz
		: float3(0.0f, 0.0f, 0.0f);
#endif

	//apply fog
	float d = length(P);

	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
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
	
	float3 specular = calculate_hair_specular(In.normal, In.tangent, lightDir, In.viewVec, In.Tex0, vSunColor.rgb);

	float4 total_light = vAmbientColor;
	total_light.rgb += (((diffuse + specular) * sun_amount));

	//float4 total_light = vAmbientColor;
	//total_light.rgb += diffuse+ * sun_amount;
	total_light.rgb += In.VertexLighting.rgb;

#if defined (SHADER_MODEL_3)
	// The same streak, made by a torch. What the lamps give the hair in LIGHT has been here
	// all along - both hair vertex shaders call calculate_point_lights_diffuse and it arrives
	// in VertexLighting - so a head in a hall has always had the right brightness and the
	// wrong material: lit like hair, shining like felt. This adds the shine and nothing else.
	//
	// NOT multiplied by sun_amount, and that is a mistake this family has already made once.
	// The weapon highlight was dark beside a torch because the whole specular was multiplied
	// by the SUN's shadow term, so a lamp was being put out by the absence of the very thing
	// it stands in for. A roof over the head has nothing to say about a torch under it.
	//
	// Inside total_light, so the hair's own colour modulates this exactly as it modulates the
	// sun's streak. Physically a highlight is light reflected off the surface of a strand and
	// should carry none of the strand's colour - but the sun term here has been tinted by it
	// since retail, and a lamp streak behaving differently from a sun streak on one head
	// would read as a fault long before the physics would.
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
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = tex1_col.a * vMaterialColor.a;
	
	Output.RGBColor = saturate(Output.RGBColor);	//do not bloom!

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);

#if defined (SHADER_MODEL_3)
	// Here and not where the term is added, because there it would be multiplied by the
	// hair's own colour - and a view whose job is to answer "is the term there at all"
	// must not be able to go black because the hair is. The alpha is left alone so the
	// cut out keeps the shape of the head.
	if (bWse2HairLampSpecularDebug)
		Output.RGBColor.rgb = lampSpecular;
#endif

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
	// The bind pose position for the blood decals, in the three free w components of this
	// very struct - the same three vs_main_standart writes, and never written here.
	// vPosition is that position already, so nothing is computed or sent for it.
	Out.SkyLightDir.w = vPosition.x;
	Out.PointLightSpecular.w = vPosition.y;
	Out.ViewDir.w = vPosition.z;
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
	

#if defined (SHADER_MODEL_3)
	// The world position, which the pixel shader turns into the sun's lookup when it wants
	// it. Written whatever the shadow mode, because more than the sun asks for it. The
	// sun's depth rides in w: see standart_shadow_coord for why that half stays here.
	Out.WorldPos.xyz = vWorldPos.xyz;

	{
		float4 sunPos = mul(matSunViewProj, vWorldPos);

		Out.WorldPos.w = sunPos.z / sunPos.w;
	}
#else
	if (PcfMode != PCF_NONE)
	{
		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		Out.ShadowTexCoord.w = 1.0f;
		Out.ShadowTexelPos = Out.ShadowTexCoord * fShadowMapSize;
	}
#endif

	if(use_bumpmap) {
		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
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

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_VERTEX_LIGHTING(Out.VertexLighting);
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
		float4 shadow_coord = STANDART_SHADOW_COORD(In);

		sun_amount = GetSunAmount(PcfMode, shadow_coord, STANDART_SHADOW_TEXEL_POS(In, shadow_coord));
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
		
		float3 vHalf = normalize( In.ViewDir + In.SunLightDir.xyz );
		fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower) * sun_amount;

		float fresnel = saturate(1.0f - dot(In.ViewDir, normal));
		Output.RGBColor += fresnel * fSpecular;

#if defined (SHADER_MODEL_3)
		// The same highlight, lit by the strongest lamp instead. Everything that describes
		// the SKIN is left exactly as the artists tuned it - the same Blinn lobe, the same
		// vSpecularColor, the same fMaterialPower, the same fresnel - and all that changes
		// is that a second light is allowed to raise it. That is the line this feature does
		// not cross: a lamp was always missing, the kernel was never wrong.
		//
		// Nothing new is carried for it. In.PointLightDir is already here, already the
		// strongest lamp the engine picked, already normalised, and already in the tangent
		// space that ViewDir and the normal map live in - the diffuse term twenty lines up
		// uses it for exactly that. So this is a half vector, a power and a multiply.
		//
		// NOT multiplied by sun_amount: a roof over the head says nothing about a torch
		// under it. The attenuation is the one the vertex shader worked out, saturate(1/dd),
		// which the retail comment there explains as keeping a lamp within a metre from
		// blooming - the diffuse takes nine tenths of it and the difference is not worth a
		// second constant when a setting already scales this.
		//
		// A COLOUR, where the sun's term above is a scalar, and that difference is the one
		// thing here that is not retail's. fSpecular above is declared float and assigned a
		// float4, so the sun's highlight has always been the RED channel of specular colour
		// times light colour, broadcast to grey. Under a sun that is nearly white, throwing
		// the other two channels away costs nothing.
		//
		// A torch is not nearly white, and the first version of this copied the truncation
		// anyway, on the argument that matching retail was the point. The frames said
		// otherwise: a grey quantity added to warm skin and then taken through the output
		// gamma comes back blue, because that curve lifts a dark channel more than a bright
		// one - measured at 1 : 2.6 : 6.0 red to blue, a cold sheen on a face lit by fire,
		// from a term that is grey in the shader. Taking the red channel of an orange lamp
		// and painting it neutral is the worst of the three choices available.
		//
		// So the lamp's own colour goes through. Nothing about the SKIN changes by it - the
		// lobe, the exponent and the fresnel are all still the ones the artists set; what
		// stops being thrown away is which colour the light is.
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
	
	//Output.RGBColor = saturate(Output.RGBColor);
	Output.RGBColor.rgb = saturate( OUTPUT_GAMMA(Output.RGBColor.rgb) );	//do not bloom!
	Output.RGBColor.a = vMaterialColor.a;
	////
	//Output.RGBColor = face_NdotL(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index] * In.PointLightDir.a;
	//Output.RGBColor.rgb += In.VertexLighting;
	//Output.RGBColor.a = 1;


#if defined (SHADER_MODEL_3)
	// The same stain the rest of the character already takes, and it belongs here
	// because these techniques do not only draw faces: the body material `skin` sits
	// on them too, so every
	// piece of bare skin an armour leaves open was the one surface in the game a blow
	// could not mark. The hits were arriving all along - drawBlood walks every mesh of
	// the skeleton and asks nothing about its material - and this was the only reader
	// that never looked.
	//
	// After the gamma and before the fog, exactly where ps_main_standart has it, so a
	// stain is the same shade on skin as on the cloth beside it.
	if (iWse2BloodHitCount > 0)
	{
		float3 bindPos = float3(In.SkyLightDir.w, In.PointLightSpecular.w, In.ViewDir.w);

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
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_NONE, true, false);
	}
}
technique face_shader_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, false);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_DEFAULT, true, false);

	}
}
technique face_shader_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, false);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, true, false);
	}
}
technique face_shader_skin_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, true, true);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_NONE, true, false);
	}
}
technique face_shader_skin_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, true, true);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_DEFAULT, true, false);

	}
}
technique face_shader_skin_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, true, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, true, false);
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
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, true, true);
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
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, true, true);
	}
}

DEFINE_LIGHTING_TECHNIQUE(faceshader_high_specular, 0, 1, 0, 0, 0)	


////////////////////
technique faceshader_simple
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, false, false);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_NONE, false, false);
	}
}
technique faceshader_simple_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, false, false);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_DEFAULT, false, false);

	}
}
technique faceshader_simple_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, false, false);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, false, false);
	}
}
technique faceshader_skin_simple
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_NONE, false, true);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_NONE, false, false);
	}
}
technique faceshader_skin_simple_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart_face_mod(PCF_DEFAULT, false, true);
		PixelShader = compile PS_PROFILE ps_main_standart_face_mod(PCF_DEFAULT, false, false);

	}
}
technique faceshader_skin_simple_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart_face_mod(PCF_NVIDIA, false, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_face_mod(PCF_NVIDIA, false, false);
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
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	vPosition.xyz += calc_flora_wind(((float3)mul(matWorld, vPosition)).xy, vWindWeight.a);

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
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x);
	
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
	
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

	vPosition.xyz += calc_flora_wind(((float3)mul(matWorld, vPosition)).xy, vWindWeight.a);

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
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x);
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VS_OUTPUT_FLORA vs_grass(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	vPosition.xyz += calc_flora_wind(((float3)mul(matWorld, vPosition)).xy, vWindWeight.a);

	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	float3 P = mul(matWorldView, vPosition); //position in view space

	Out.Tex0 = tc;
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
	
	//    clip(tex_col.a - 0.05f);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y);
	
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
	
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_grass_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

	vPosition.xyz += calc_flora_wind(((float3)mul(matWorld, vPosition)).xy, vWindWeight.a);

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
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y);
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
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
	// technique. Only rgb: the alpha of the vertex colour is how the map's layers blend over
	// one another, and the bake never touched it either.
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
#if defined (SHADER_MODEL_3)
	float4 point_lights = 0;
#endif
	#ifndef USE_LIGHTING_PASS
#if defined (SHADER_MODEL_3)
	point_lights = calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
	diffuse_light += point_lights;
#else
	diffuse_light += calculate_point_lights_diffuse(vWorldPos, vWorldN, false, false);
#endif
	#endif
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	// The only product vColor reaches in this technique: ps_main_map_bump builds its sun term
	// without the vertex colour, on purpose. Ahead of the debug override below, so that view
	// stays the lamps alone.
	Out.Color.rgb *= get_map_relief_shading(vWorldN);

#if defined (SHADER_MODEL_3)
	// The lamps alone. Most of what stands in a tavern is drawn by this technique, not
	// by the bump ones, so without this the debug view misses the meshes the question
	// is about. The albedo still multiplies this in the pixel shader, which the vertex
	// side cannot prevent and which does not hide where the light falls; the sun needs
	// no zeroing indoors, its diffuse being black there.
	if (bStaticMeshPointLightsDebug)
		Out.Color = float4(point_lights.rgb, 1.0f);
#endif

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
	// The sun term below carries no vertex colour, so the colour is the only product the
	// bake reaches here.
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
	// As above, and this is the technique the mountains themselves are drawn with - the one
	// the whole correction is for.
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
	Out.PointLightDir.rgb = 2.0f * vPointLightDir.rgb - 1.0f;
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
