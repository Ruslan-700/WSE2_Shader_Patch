// Shader model. The compile profiles are named below by the job they do rather than by a
// version, so that one source yields both the shader model 2 pair and a shader model 3
// build from the same technique declarations. This is the structure WSE2 uses for Native,
// brought here unchanged so that the two sources can be compared and kept in step.
//
// SHADER_MODEL_3 collapses all four onto vs_3_0/ps_3_0: the split only ever existed to work
// around the 64 instruction ceiling of ps_2_0 and the registers ps_2_a adds, and a card that
// runs ps_3_0 runs every shader here. An effect holding ps_3_0 shaders will not load at all
// below shader model 3, which is why it is built under a name of its own - see compile_fx.bat.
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

#include "fx_configuration.h"

// Shader model 2 clamps a COLOR interpolator to [0,1] in hardware; shader model 3 does not,
// so a vertex colour that ran over used to be cut and now arrives whole. Applied before each
// return rather than at the writes, so anything done to the member afterwards is covered.
#if defined (SHADER_MODEL_3)
	#define CLAMP_COLOR_OUTPUT(c)	(c) = saturate(c)
#else
	#define CLAMP_COLOR_OUTPUT(c)
#endif

// See the note on vFogColor. Under shader model 2 this is empty and the fixed function stage
// does the work, which is why the two profiles still build byte for byte as they did.
#if defined (SHADER_MODEL_3)
	#define APPLY_FOG(col_rgb, fog)	(col_rgb) = lerp(vFogColor.rgb, (col_rgb), apply_fog_tint(saturate(lerp(1.0f, (fog), vFogColor.a))))
#else
	#define APPLY_FOG(col_rgb, fog)
#endif	// source code dependent configration definitions..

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

// Where the world normal rides, and the one place that knows it. Tex0.zw, which Native uses, is
// taken here by the environment map's coordinate, so the three carriers lend their w instead.
// Without a normal map the interpolated SunLightDir already IS that normal.
#if defined (SHADER_MODEL_3)
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	((use_bumpmap) ? half3((In).SunLightDir.w, (In).SkyLightDir.w, (In).ViewDir.w) : (In).SunLightDir.xyz)
#else
	#define STANDART_WORLD_NORMAL(In, use_bumpmap)	half3(0.0h, 0.0h, 1.0h)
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
#define PCF_DEFAULT				1
#define PCF_NVIDIA				2


//#define INCLUDE_VERTEX_LIGHTING
#define VERTEX_LIGHTING_SCALER   1.0h	//used for diffuse calculation
#define VERTEX_LIGHTING_SPECULAR_SCALER   1.0h

#define USE_PRECOMPILED_SHADER_LISTS


// Put this in unreachable code blocks. The thousand iteration loop is the canary: it cannot
// fit any shader model 2 profile, so a block that was supposed to be unreachable and is not
// fails the build loudly instead of shipping wrong.
//
// Shader model 3 has room for the loop, so the trick stops working there - the compiler just
// unrolls or loops and the effect builds. Mark the pixel instead: one instruction, in a branch
// that folds away in every shipped permutation, and magenta is not missed.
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
//#define SPEEDTREE_SHADERS
#define OCEAN_SHADERS
//#define CLOTH_SHADERS
#ifdef USE_NEW_TREE_SYSTEM
#define NEWTREE_SHADERS
#endif

//TODOC0: USE_REGISTERED_SAMPLERS

#ifdef CLOTH_SHADERS
//TODOC0change naming for vertex fetch
texture PositionTexture;
sampler PositionSampler : register(s0) = sampler_state { 
    Texture   = <PositionTexture>;
    AddressU = CLAMP;
    AddressV = CLAMP;
    MinFilter = POINT;
    MagFilter = POINT;
};


texture PrevPositionTexture;
sampler PrevPositionSampler : register(s1) = sampler_state { 
    Texture   = <PrevPositionTexture>;
    AddressU = CLAMP;
    AddressV = CLAMP;
    MinFilter = POINT;
    MagFilter = POINT;
};

texture NormalTexture;
sampler NormalSampler : register(s2) = sampler_state { 
    Texture   = <NormalTexture>;
    AddressU = CLAMP;
    AddressV = CLAMP;
    MinFilter = LINEAR;
    MagFilter = LINEAR;
};
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef PER_MESH_CONSTANTS
  cbuffer SkinningMatrixConstants
  {
    float4x4 matWorldArray[NUM_WORLD_MATRICES] : WORLDMATRIXARRAY;
    //float4   matBoneOriginArray[NUM_WORLD_MATRICES];
  }  
  
  cbuffer MeshConstants
  {  
    float4x4 matWorld;
    
    float4 vMaterialColor = float4(255.f/255.f, 230.f/255.f, 200.f/255.f, 1.0f);
    float4 vMaterialColor2;
    
    float spec_coef = 1.0f;	//valid value after module_data!
    // The distance at which grass fades out, in metres. This was a literal 50 inside
    // vs_grass and its variants. The engine sends the configured grass draw distance
    // here, never below 50, and reads the same value back for the terrain generator's
    // block radius, so the two cannot drift. The default is load-bearing: an engine
    // that knows nothing of this uniform leaves it at 50, and grass behaves exactly as
    // it always did.
    float grass_detail = 50.0f;
    float4 vSpecularColor = float4(5, 5, 5, 5);
    
    float fMaterialPower = 16.f;
  }
#endif

////////////////////////////////////////
#ifdef PER_FRAME_CONSTANTS
  cbuffer FrameConstants
  {
    float time_var = 1.0f;
  }
  
  cbuffer ViewConstants
  {
    float4x4 matWorldViewProj;
    float4x4 matViewProj;
    
    float4 vCameraPos;
   
    float4x4 matSunViewProj;
  }
  
  cbuffer WaterViewConstants
  {
    float4x4 matWaterViewProj;
    float4x4 matWaterWorldViewProj;
    float4 texture_offset = {0,0,0,0};
  }
#endif

////////////////////////////////////////
#ifdef PER_SCENE_CONSTANTS
	cbuffer SceneConstants
  {
    float vFloraWindStrength = 0.14f;
    float vWaterWindStrength = 0.14f;

    float4 vAmbientColor = float4(64.f/255.f, 64.f/255.f, 64.f/255.f, 1.0f);
    float4 vGroundAmbientColor = float4(84.f/255.f, 44.f/255.f, 54.f/255.f, 1.0f);
    
    float3 vSkyLightDir;
    float4 vSkyLightColor;
    float3 vSunDir;
    float4 vSunColor;   
    
    // The fog colour, and whether there is fog at all in its alpha. Shader model 2 never needed
// it here - the fixed function stage read D3DRS_FOGCOLOR - so the module never declared it.
// The default carries: alpha zero is the engine saying nothing, and APPLY_FOG then leaves
// the colour exactly as it was.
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
// How far the loose ends of a head of hair swing, one being the amplitude this was tuned
// at - about a centimetre at the tip of a long lock. Zero is retail to the bit: the hair
// stands welded to the skull, which is what an engine that never heard of this leaves
// behind.
//
// Declared in BOTH shader models on purpose, and so another deliberate break in the
// byte for byte agreement of the model 2 build. The reason is that hair standing still
// on a walking man reads as dead, and which of two shader models a player's card happens
// to take is no ground for giving one of them a dead head. It costs a dozen vertex
// instructions on a single shader, which even the hardware that ends up on model 2 will
// not notice - Viking Conquest, where this comes from, compiles the same thing at
// vs_2_0 - and it is not ported THERE, because that is where it comes from:
// vs_hair_aniso swings its own hair already, and ours beside theirs would be a
// second source of displacement on one mesh.
float fWse2HairSway = 0.0f;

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
// The sky, projected onto nine spherical harmonics at scene load and sent every frame. The
// first three say what the sky gives at a height whichever way one turns, which the hemisphere
// already knows; the other six say which way round the horizon it comes from, which two flat
// colours cannot say at all.
//
// [0].w is the strength, and zero there is no sky - which is what an engine that never heard of
// this sends, and what the engine itself sends at night and indoors.
//
// The tenth entry belongs to the reflection rather than the ambient: xyz is one over the cube's
// own average, per channel, and w the strength. Zero there is no reflection.
float4 vWse2SkyCube[10] = {
	{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
	{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
	{0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f},
	{0.0f, 0.0f, 0.0f, 0.0f}};
// The sky cube on its own, as the multiplier it is: mid grey is one, brighter is where the cube
// lifts the ambient and darker where it lowers it.
bool bSkyAmbientCubeDebug = false;
// The air between a surface and whatever it reflects: rgb is the fog's own colour and w how far
// towards it the reflection has gone. Zero in w is clear air.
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
    
    float reflection_factor;
  };
  
#endif

////////////////////////////////////////
#ifdef APPLICATION_CONSTANTS
  cbuffer ApplicationConstants
  { 
    static const float input_gamma = 2.2f;

    bool use_depth_effects = false;
    // How much of the sun's glow a surface standing in front of it may take, as a share of the
    // whole flare. One is retail: the smaller of a depth and one is that depth, so an engine that
    // never heard of this parameter leaves the sun flare exactly as it was.
    float fWse2SunFlareAirlight = 1.0f;
    
    float fShadowMapSize = 4096;  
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

    
    float4 output_gamma = float4(2.2f, 2.2f, 2.2f, 2.2f);			//STR: float4 yapyldy
    float4 output_gamma_inv = float4(1.0f / 2.2f, 1.0f / 2.2f, 1.0f / 2.2f, 1.0f / 2.2f);
    
    float far_clip_Inv;
    float4 vDepthRT_HalfPixel_ViewportSizeInv;    
    
    static const float map_normal_detail_factor = 1.4f;
    static const float uv_2_scale = 1.237;
    static const float fShadowBias = 0.00002f;//-0.000002f;
    
    #ifdef USE_NEW_TREE_SYSTEM
      float flora_detail = 40.0f;
      #define flora_detail_fade 		(flora_detail*FLORA_DETAIL_FADE_MUL)
      #define flora_detail_fade_inv 	(flora_detail-flora_detail_fade)
      #define flora_detail_clip 		(max(0,flora_detail_fade - 20.0f))
    #endif
    
    float4 debug_vector = {0,0,0,1};
  };
  
  // unused crap.
  cbuffer UnusedConstants
  {
    int iLightPointCount;
    int	iLightIndices[NUM_SIMUL_LIGHTS] = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    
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
    
    float4x4 matView;
    float4x4 matWorldView;
    bool bUseMotionBlur = false;
    float4x4 matMotionBlur;
    
    #ifdef USE_LIGHTING_PASS
      int light_count_this_pass = 1;
      float4 g_vPointLightPosXYZ_InvRadius[MAX_LIGHTS_PER_PASS];
      float4 g_vPointLightColor[MAX_LIGHTS_PER_PASS];
    #endif
   }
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
	// material to a mesh's own environment map.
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
// The baked sky, on the register DiffuseTextureSamplerNoWrap holds - declared in every branch of
// this file and sampled by nothing at all, so it shares a slot with no one.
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
	sampler DiffuseTextureSamplerNoWrap : register(fx_DiffuseTextureSamplerNoWrap_RegisterS 	) = sampler_state	{  Texture = diffuse_texture;	};	//STR_TODO: kullanilmiyor?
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
	sampler DiffuseTextureSamplerNoWrap = sampler_state	{  Texture = diffuse_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	};	//STR_TODO: kullanilmiyor?
	sampler GrassTextureSampler 		= sampler_state	{  Texture = diffuse_texture;	AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR;	}; 
	
	#endif
	
#else 

	sampler ReflectionTextureSampler 	: register(fx_ReflectionTextureSampler_RegisterS 		); 
	sampler EnvTextureSampler			: register(fx_EnvTextureSampler_RegisterS				); 
	sampler Diffuse2Sampler 			: register(fx_Diffuse2Sampler_RegisterS 				); 
	sampler NormalTextureSampler		: register(fx_NormalTextureSampler_RegisterS			); 
	sampler SpecularTextureSampler 		: register(fx_SpecularTextureSampler_RegisterS 			); 
	sampler DepthTextureSampler 		: register(fx_DepthTextureSampler_RegisterS 			);  
	sampler CubicTextureSampler 		: register(fx_CubicTextureSampler_RegisterS 			);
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
	half4 RGBColor : COLOR;
};

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef FUNCTIONS
half GetSunAmount(uniform const int PcfMode, half3 ShadowTexCoord, half2 ShadowTexelPos)	//STR_TODO: ShadowTexCoord.w ==1.0 ->not needed!
{
	half sun_amount;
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

			sun_amount = 0.0h;

			[unroll] for (int y = -1; y <= 1; ++y)
			{
				[unroll] for (int x = -1; x <= 1; ++x)
					sun_amount += tex2Dproj(ShadowmapTextureSampler, half4(ShadowTexCoord, 1.0h) + float4(float2(x, y) * vShadowMapSoftTexels * fShadowMapNextPixel, 0.0f, 0.0f)).r
						* (pcfWeights[x + 1] * pcfWeights[y + 1]);
			}

			sun_amount *= 1.0h / 16.0h;
		}
		else
#endif
		//sun_amount = tex2D(ShadowmapTextureSampler, ShadowTexCoord).r;
		sun_amount = tex2Dproj(ShadowmapTextureSampler, half4(ShadowTexCoord, 1.0h)).r;
	}
	else
	{
		half2 lerps = frac(ShadowTexelPos);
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

			sun_amount = 0.0h;

			[unroll] for (int y = 0; y < 4; ++y)
			{
				[unroll] for (int x = 0; x < 4; ++x)
				{
					float2 tex = ShadowTexCoord.xy + float2(x - 1, y - 1) * fShadowMapNextPixel;
					sun_amount += ((tex2D(ShadowmapTextureSampler, tex).r < ShadowTexCoord.z)? 0.0h: 1.0h) * wx[x] * wy[y];
				}
			}

			sun_amount /= dot(wx, 1.0f) * dot(wy, 1.0f);
		}
		else
		{
#endif
		//read in bilerp stamp, doing the shadow checks
		half sourcevals[4];
		sourcevals[0] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy).r < ShadowTexCoord.z)? 0.0h: 1.0h;
		sourcevals[1] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + half2(fShadowMapNextPixel, 0)).r < ShadowTexCoord.z)? 0.0h: 1.0h;
		sourcevals[2] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + half2(0, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0h: 1.0h;
		sourcevals[3] = (tex2D(ShadowmapTextureSampler, ShadowTexCoord.xy + half2(fShadowMapNextPixel, fShadowMapNextPixel)).r < ShadowTexCoord.z)? 0.0h: 1.0h;

		// lerp between the shadow values to calculate our light amount
		sun_amount = lerp(lerp(sourcevals[0], sourcevals[1], lerps.x), lerp(sourcevals[2], sourcevals[3], lerps.x), lerps.y);
#if defined (SHADER_MODEL_3)
		}
#endif
	}
	return sun_amount;
}

half GetSunAmountNvidia(half3 ShadowTexCoord)	//STR_TODO: ShadowTexCoord.w ==1.0 ->not needed!
{
	return tex2Dproj(ShadowmapTextureSampler, half4(ShadowTexCoord, 1.0h)).r;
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

float HairSingleSpecularTerm(half3 T, half3 H, float exponent)
{
    float dotTH = dot(T, H);
    float sinTH = sqrt(1.0 - dotTH*dotTH);
    return pow(sinTH, exponent);
}

half3 ShiftTangent(float3 T, half3 N, float shiftAmount)
{
    return normalize(T + shiftAmount * N);
}

half3 calculate_hair_specular(half3 normal, float3 tangent, half3 lightVec, half3 viewVec, float2 tc)
{
	// shift tangents
	half shiftTex = tex2D(Diffuse2Sampler, tc).a;
	
	half3 T1 = ShiftTangent(tangent, normal, specularShift.x + shiftTex);
	half3 T2 = ShiftTangent(tangent, normal, specularShift.y + shiftTex);

	half3 H = normalize(lightVec + viewVec);
	half3 specular = vSunColor.xyz * specularColor0 * HairSingleSpecularTerm(T1, H, specularExp.x);
	half3 specular2 = vSunColor.xyz * specularColor1 * HairSingleSpecularTerm(T2, H, specularExp.y);
	half specularMask = tex2D(Diffuse2Sampler, tc * 10.0f).a;	// modulate secondary specular term with noise
	specular2 *= specularMask;
	half specularAttenuation = saturate(1.75 * dot(normal, lightVec) + 0.25);
	specular = (specular + specular2) * specularAttenuation;
	
	return specular;
}

half HairDiffuseTerm(half3 N, half3 L)
{
    return saturate(0.75 * dot(N, L) + 0.25);
}

half face_NdotL(half3 n, half3 l) 
{

	half wNdotL = dot(n.xyz, l.xyz);
	return saturate(max(0.2h * (wNdotL + 0.9h),wNdotL));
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

half4 calculate_point_lights_diffuse(const float3 vWorldPos, const half3 vWorldN, const bool face_like_NdotL) 
{
	half4 total = 0;
  [loop]
  for(int j = 0; j < iLightPointCount; j++)
  {
    int i = iLightIndices[j];
    half3 point_to_light = vLightPosDir[i]-vWorldPos;
    half LD = dot(point_to_light, point_to_light);
    //half3 L = normalize(point_to_light);
    half wNdotL = dot(vWorldN, point_to_light);
    
    half fAtten = VERTEX_LIGHTING_SCALER / LD * point_light_window(LD, vLightRangeSqInv[i]);
    //compute diffuse color
    if(face_like_NdotL) 
    {
      total += max(0.2h * (wNdotL + 0.9h), wNdotL) * vLightDiffuse[i] * fAtten;
    }
    else 
    {
      total += saturate(wNdotL) * vLightDiffuse[i] * fAtten;
    }
  }
	return total;
}

half3 calculate_point_lights_diffuse_ex_1(const float3 vWorldPos, const half3 vWorldN, const bool face_like_NdotL) 
{
	half3 total = 0;
  [loop]
  for(int j = 0; j < iLightPointCount; j++)
  {
  //  if(j != 0)
  //  {
      int i = iLightIndices[j];
      half3 point_to_light = vLightPosDir[i]-vWorldPos;
      half LD = dot(point_to_light, point_to_light);
      //half3 L = normalize(point_to_light);
      half wNdotL = dot(vWorldN, point_to_light);

      half fAtten = VERTEX_LIGHTING_SCALER / LD * point_light_window(LD, vLightRangeSqInv[i]);
      //compute diffuse color
      if(face_like_NdotL) 
      {
        total += max(0.2h * (wNdotL + 0.9h), wNdotL) * vLightDiffuse[i].rgb * fAtten;
      }
      else 
      {
        total += saturate(wNdotL) * vLightDiffuse[i].rgb * fAtten;
      }
 //   }
  }
	return total;
}

/* half4 calculate_point_lights_specular(const float3 vWorldPos, const half3 vWorldN, const float3 vWorldView, const bool exclude_0)
{
	//const int exclude_index = 0;
	
	half4 total = 0;
	for(int i = 0; i < iLightPointCount; i++)
	{
		//if(!exclude_0 || j != exclude_index)	//commenting out exclude_0 will introduce double effect of light0, but prevents loop bug of fxc
		{
			//int i = iLightIndices[j];
			float3 point_to_light = vLightPosDir[i]-vWorldPos;
			float LD = dot(point_to_light, point_to_light);
			half3 L = normalize(point_to_light);
					
			float fAtten = VERTEX_LIGHTING_SPECULAR_SCALER / LD;
				
			half3 vHalf = normalize( vWorldView + L );
			total += fAtten * vLightDiffuse[i] * pow( saturate(dot(vHalf, vWorldN)), fMaterialPower); 
		}
	}
	return total;
} */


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
// On the specular stage, which the water techniques never read: a sampler register is shared
// per PASS, so this costs none of its own.
sampler FoamTextureSampler : register(fx_SpecularTextureSampler_RegisterS) = sampler_state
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

half3 get_ambientTerm( uint ambientTermType, half3 normal, half3 DirToSky, half sun_amount, half3 DirToSun, half3 worldNormal )
{
	half3 ambientTerm;
	if(ambientTermType == 0)	//constant
	{
		ambientTerm = vAmbientColor.rgb;
	}
	else if(ambientTermType == 1)	//hemisphere
	{
		half3 g_vGroundColorTEMP = vGroundAmbientColor.rgb * sun_amount;
		
		half lerpFactor = (dot(normal, DirToSky) + 1.0h) * 0.5h;
		
		ambientTerm = lerp( g_vGroundColorTEMP, vAmbientColor.rgb, lerpFactor);
#if defined (SHADER_MODEL_3)
		if (bDirectionalAmbient)
		{
			// A surface facing the horizon sees neither the zenith nor the ground but the band of
			// air between them, whose colour the fog already describes. Taken as a HUE and applied
			// as a tint, never as a level: the fog colour is an absolute radiance and indoors the
			// ambient is a hundredth of it, so blending toward it would put daylight on a cellar
			// wall. Normalised by its own brightness, so this can only shift the colour.
			half3 fogHue = vFogColor.rgb / (dot(vFogColor.rgb, 0.3333h) + 0.001h);
			ambientTerm *= lerp(1.0h, fogHue, 1.0h - abs(dot(normal, DirToSky)));

			// And the sky is brightest around the sun. Scattered light, not the sun itself, so it
			// is NOT multiplied by the shadow term - a wall in shadow still faces that part of the
			// sky. Wide and weak on purpose: it is meant to tint a face, not to light it.
			half sunLobe = saturate(dot(normal, DirToSun));
			ambientTerm += vSunColor.rgb * (0.15h * sunLobe * sunLobe);
		}
#endif

#if defined (SHADER_MODEL_3)
		// The sky's own direction, where the engine baked it. This MULTIPLIES rather than
		// replaces: the hemisphere follows the normal map while this is a smooth function of
		// the vertex normal, so the product keeps the bump detail of the one and the direction
		// of the other.
		ambientTerm *= get_sky_cube_shape(worldNormal);
#endif
	}
	/* else //if(ambientTermType == 2)	//ambient cube 
	{
		half3 cubeColor = texCUBE(CubicTextureSampler, normal).rgb;
		ambientTerm = vAmbientColor.rgb * cubeColor.rgb;
	} */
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
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_name(PCF_NVIDIA); \
							PixelShader = compile PS_PROFILE_EXT ps_name(PCF_NVIDIA);} } 

#define DEFINE_TECHNIQUES_HIGH(tech_name, vs_name, ps_name)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_NONE); \
							PixelShader = compile PS_PROFILE_HIGH ps_name(PCF_NONE);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_name(PCF_DEFAULT); \
							PixelShader = compile PS_PROFILE_HIGH ps_name(PCF_DEFAULT);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_name(PCF_NVIDIA); \
							PixelShader = compile PS_PROFILE_EXT ps_name(PCF_NVIDIA);} } 
              
#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef USE_LIGHTING_PASS

//#define USE_WORLD_SPACE_LIGHTING
struct VS_OUTPUT_LIGTING
{
	float4 Pos					: POSITION;
	
	half4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float3 WorldPos				: TEXCOORD1;
	float3 ViewDir				: TEXCOORD2;
	
	half3 WorldNormal			: TEXCOORD3;
#ifdef USE_WORLD_SPACE_LIGHTING
	half3 WorldTangent			: TEXCOORD4;
	half3 WorldBinormal		: TEXCOORD5;
	//float4 LightAttens			: TEXCOORD6;	//STR_TODO??
#else 
	half3 LightDir1		: TEXCOORD4;
	half3 LightDir2		: TEXCOORD5;
	half3 LightDir3		: TEXCOORD6;
#endif
};

VS_OUTPUT_LIGTING vs_main_standart_light (	uniform const int use_bumpmap, uniform const int use_skinning, uniform const int use_specularfactor,
											float4 vPosition : POSITION, float2 tc : TEXCOORD0,  
											float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, 
											float4 vVertexColor : COLOR0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_LIGTING, Out);
	
	
	float4 vObjectPos;
	half3 vObjectN, vObjectT, vObjectB;
	
	#ifdef USE_WORLD_SPACE_LIGHTING
	vObjectT = half3(1,0,0);
	vObjectB = half3(0,1,0);
	#endif
	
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
			
			vObjectB = /* normalize*/( cross( vObjectN, vObjectT ));
 			bool left_handed = (dot(cross(vNormal,vTangent),vBinormal) < 0.0h);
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

	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Tex0 = tc;


	float4 vWorldPos = (float4)mul(matWorld, vObjectPos);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN));
	
	
	half3 vWorldB = normalize(mul((float3x3)matWorld, vObjectB));
	half3 vWorldT  = normalize(mul((float3x3)matWorld, vObjectT));
		
	if(use_bumpmap) 
	{
		half3x3 TBNMatrix = half3x3(vWorldT, vWorldB, vWorldN);
		
		if(use_specularfactor)
		{
			Out.ViewDir = /* normalize-*/(mul(TBNMatrix, normalize(vCameraPos.xyz - vWorldPos.xyz)));
		}
	}
	else 
	{
		if(use_specularfactor)
		{
			Out.ViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		}
	}

	
	Out.WorldPos = vWorldPos;
	Out.VertexColor = vVertexColor;
	Out.WorldNormal = vWorldN;

#ifdef USE_WORLD_SPACE_LIGHTING
	Out.WorldTangent = vWorldT;
	Out.WorldBinormal = vWorldB;
#else 
	//for(int il = 0 ; il < MAX_LIGHTS_PER_PASS; il++) 
	{
		Out.LightDir1 = g_vPointLightPosXYZ_InvRadius[0].a  * (g_vPointLightPosXYZ_InvRadius[0].xyz-vWorldPos);
		Out.LightDir2 = g_vPointLightPosXYZ_InvRadius[1].a  * (g_vPointLightPosXYZ_InvRadius[1].xyz-vWorldPos);
		Out.LightDir3 = g_vPointLightPosXYZ_InvRadius[2].a  * (g_vPointLightPosXYZ_InvRadius[2].xyz-vWorldPos);
		                                                                           
		if(use_bumpmap)
		{
			half3x3 TBNMatrix = half3x3(vWorldT, vWorldB, vWorldN);
			Out.LightDir1 = mul(TBNMatrix, Out.LightDir1);
			Out.LightDir2 = mul(TBNMatrix, Out.LightDir2);
			Out.LightDir3 = mul(TBNMatrix, Out.LightDir3);
		}
	}
#endif			
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}

float calculate_cubic_shadow(uniform const int use_shadows, float3 point_to_light) 
{
	float total_shadow = 0;
	
	static const float invSize = 1.0f/512;
	
	if(use_shadows == 3)
	{
		float3 samples[6] = { 	 invSize,  	0, 			0,
								-invSize,  	0, 			0,
								 0, 		invSize, 	0,
								 0, 		-invSize, 	0,
								 0, 		0,		invSize,
								 0, 		0, 		-invSize};
				
		float light_len = length(point_to_light);
		static const float sample_radius = 0.314f;
		for(int i = 0; i < 6; i++) {
		
			float3 tc = point_to_light + samples[i] * sample_radius;
			float shadow_len = texCUBE(CubicTextureSampler, tc).x;
			
			total_shadow += float(light_len < shadow_len);
		}
		total_shadow /= 6;
	}
	else if(use_shadows == 2) 
	{
		float3 samples[4] = { 	 invSize,  	0, 			0,
								-invSize,  	0, 			0,
								 0, 		invSize, 	0,
								 0, 		-invSize, 	0};
				
		float light_len = length(point_to_light);
		static const float sample_radius = 0.314f;
		for(int i = 0; i < 4; i++) {
		
			float3 tc = point_to_light + samples[i] * sample_radius;
			float shadow_len = texCUBE(CubicTextureSampler, tc).x;
			
			total_shadow += float(light_len < shadow_len);
		}
		total_shadow *= 0.2f;
	}
	else if(use_shadows == 1)
	{
		float shadow_len = texCUBE(CubicTextureSampler, point_to_light).x;
		float light_len = length(point_to_light);
		total_shadow = float(light_len < shadow_len);
	}
	else //if(use_shadows == 0)
	{
		total_shadow = 1;
	}
	return total_shadow;
}


half4 calculate_light_factor(half4 light_color, float3 point_to_light, float3 point_to_light_TBN, half3 normal, float3 viewdir, half4 tex_col, half4 specColor, uniform const int use_specularfactor)
{
	half4 final_color;
	
	half lVec_d2 = dot(point_to_light, point_to_light);
	half lightAtten =  saturate(1.0 - lVec_d2);
	//clip(lightAtten-0.0000001f);
		
	//STR_TODO: uniform? 
	static const int use_shadows = 0;	//0: no shadow; 1: hard; 2:four fetch soft; 3:six fetch soft
	float total_shadow = calculate_cubic_shadow(use_shadows, point_to_light);
	
	
	final_color.rgb = total_shadow * light_color;
	final_color.rgb *= tex_col.rgb;
	
	//add diffuse term
	half diffuseTerm = saturate(dot(point_to_light_TBN, normal));
	final_color.rgb *= diffuseTerm;
	
	//add specular term 
	if(use_specularfactor) {
		half4 light_specColor = specColor * light_color; 	//dec. spec term to remove "effective light change" artifacts
		half3 vHalf = normalize( viewdir + point_to_light_TBN );
		half3 specularTerm = light_specColor.rgb * pow( saturate(dot(vHalf, normal)), fMaterialPower);
	
		final_color.rgb += specularTerm;
	}
	
	//final_color.rgb *= lightAtten;
	final_color.a = lightAtten;
	
	return final_color;
}

PS_OUTPUT ps_main_standart_light( VS_OUTPUT_LIGTING In, uniform const int light_count, uniform const int use_dxt5, 
									uniform const int use_bumpmap, uniform const int use_specularfactor, uniform const int use_specularmap)
{ 
	PS_OUTPUT Output;
	
	float3 world_pos = In.WorldPos;
	float3 viewdir = In.ViewDir;
	
	float4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	half3 normal;	
	if(use_bumpmap)
	{	
		if(use_dxt5)
		{
			normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0h);
			normal.z = sqrt(1.0h - dot(normal.xy, normal.xy));
		}
		else 
		{
			normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0h);
		}
	}
	else 
	{
		if(use_dxt5) { GIVE_ERROR_HERE; }
		normal = In.WorldNormal;
	}
	
	
	half4 specColor;
	if(use_specularfactor)	
	{
		specColor = 0.1 * spec_coef * vSpecularColor;
		if(use_specularmap) {
			half spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0).rgb,0.33);	//get more precision from specularmap
			specColor *= spec_tex_factor;
		}
		else //if(use_specular_alpha)	//is that always true?
		{
			specColor *= tex_col.a;
		}
	}
	else if(use_specularmap) {
		GIVE_ERROR_HERE; 
	}
	
	#ifdef USE_WORLD_SPACE_LIGHTING
	half3x3 TBNMatrix = half3x3(In.WorldTangent, In.WorldBinormal, In.WorldNormal);
	#endif
	
	Output.RGBColor.rgb = 0.0h;
	Output.RGBColor.a = 1.0h;
	//float3 total_atten = 0.0f;
	for(int il = 0; il < light_count; il++)
	{
		if(g_vPointLightPosXYZ_InvRadius[il].a == 0.0f) break;
		
		float3 point_to_light = g_vPointLightPosXYZ_InvRadius[il].a  * (g_vPointLightPosXYZ_InvRadius[il].xyz-world_pos);
		#ifdef USE_WORLD_SPACE_LIGHTING
			float3 point_to_light_TBN = mul(TBNMatrix, point_to_light);	//STR_TODO!
		#else 
			float3 point_to_light_TBN = (il == 0) ? In.LightDir1.xyz : ((il == 1) ? In.LightDir2.xyz : In.LightDir3.xyz);
		#endif
		half4 light_color = g_vPointLightColor[il];
	
		float4 cur_light_factor = calculate_light_factor(light_color, point_to_light, point_to_light_TBN, normal, viewdir, tex_col, specColor, use_specularfactor);
		half3 cur_light = cur_light_factor.rgb;
		half atten = cur_light_factor.a;
		//total_atten += ((il == 0) ? float3(1,0,0) : ((il == 1) ? float3(0,1,0) : float3(0,0,1))) * atten;
		
		Output.RGBColor.rgb += cur_light * atten * 0.02;
	}
	
	//STR_TODO?
	//OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	if(false)	//blend?
	{Output.RGBColor.rgb *= tex_col.a;}
	
	return Output;
}


#ifdef USE_PRECOMPILED_SHADER_LISTS
VertexShader light_vertex_shaders[] = { compile VS_PROFILE vs_main_standart_light(0,0,0), 
										compile VS_PROFILE vs_main_standart_light(0,0,1), 
										compile VS_PROFILE vs_main_standart_light(0,1,0), 
										compile VS_PROFILE vs_main_standart_light(0,1,1), 
										compile VS_PROFILE vs_main_standart_light(1,0,0), 
										compile VS_PROFILE vs_main_standart_light(1,0,1), 
										compile VS_PROFILE vs_main_standart_light(1,1,0), 
										compile VS_PROFILE vs_main_standart_light(1,1,1)};
											
PixelShader one_light_pixel_shaders[] = { 	compile PS_PROFILE ps_main_standart_light(1,0,0,0,0), 
											NULL, 
											compile PS_PROFILE ps_main_standart_light(1,0,0,1,0), 
											compile PS_PROFILE ps_main_standart_light(1,0,0,1,1), 
											compile PS_PROFILE ps_main_standart_light(1,0,1,0,0), 
											NULL, 
											compile PS_PROFILE ps_main_standart_light(1,0,1,1,0), 
											compile PS_PROFILE ps_main_standart_light(1,0,1,1,1),
											
											//dxt5:
											compile PS_PROFILE ps_main_standart_light(1,1,0,0,0), 
											NULL, 
											compile PS_PROFILE ps_main_standart_light(1,1,0,1,0), 
											compile PS_PROFILE ps_main_standart_light(1,1,0,1,1), 
											compile PS_PROFILE ps_main_standart_light(1,1,1,0,0), 
											NULL, 
											compile PS_PROFILE ps_main_standart_light(1,1,1,1,0), 
											compile PS_PROFILE ps_main_standart_light(1,1,1,1,1)};
											
PixelShader two_light_pixel_shaders[] = { 	compile PS_PROFILE_HIGH ps_main_standart_light(2,0,0,0,0), 
											NULL,                                   
											compile PS_PROFILE_HIGH ps_main_standart_light(2,0,0,1,0), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,0,0,1,1), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,0,1,0,0), 
											NULL,                                   
											compile PS_PROFILE_HIGH ps_main_standart_light(2,0,1,1,0), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,0,1,1,1),
											
											//dxt5:
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,0,0,0), 
											NULL,                                   
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,0,1,0), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,0,1,1), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,1,0,0), 
											NULL,                                   
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,1,1,0), 
											compile PS_PROFILE_HIGH ps_main_standart_light(2,1,1,1,1)};

#define DEFINE_LIGHTING_TECHNIQUE(tech_name, use_dxt5, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)	\
				technique tech_name##_LIGHT1	\
				{ pass P0 { VertexShader = light_vertex_shaders[ (4*use_bumpmap) + (2*use_skinning) + use_specularfactor ];\
							PixelShader = one_light_pixel_shaders[ (8*use_dxt5) + (4*use_bumpmap) + (2*use_specularfactor) + use_specularmap ]; } } \
				technique tech_name##_LIGHT2	\
				{ pass P0 { VertexShader = light_vertex_shaders[ (4*use_bumpmap) + (2*use_skinning) + use_specularfactor ];\
							PixelShader = two_light_pixel_shaders[ (8*use_dxt5) + (4*use_bumpmap) + (2*use_specularfactor) + use_specularmap ]; } } 
							
#else 

#define DEFINE_LIGHTING_TECHNIQUE(tech_name, use_dxt5, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)	\
				technique tech_name##_LIGHT1	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_light(use_bumpmap,use_skinning,use_specularfactor);\
							PixelShader = compile PS_PROFILE ps_main_standart_light(1,use_dxt5,use_bumpmap,use_specularfactor, use_specularmap); } } \
				technique tech_name##_LIGHT2	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_light(use_bumpmap,use_skinning,use_specularfactor);\
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart_light(2,use_dxt5,use_bumpmap,use_specularfactor, use_specularmap); } } 
							
#endif //USE_PRECOMPILED_SHADER_LISTS

#else	

#define	DEFINE_LIGHTING_TECHNIQUE(tech_name, use_dxt5, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
							
#endif	//USE_LIGHTING_PASS

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef MISC_SHADERS	//notexture, clear_floating_point_buffer, diffuse_no_shadow, simple_shading, simple_shading_no_filter, no_shading, no_shading_no_alpha

//shared vs_font
struct VS_OUTPUT_FONT
{
	float4 Pos					: POSITION;
	
	half4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
  
  float  Fog				    : FOG;
};
VS_OUTPUT_FONT vs_font(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_FONT Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
	float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	float3 vWorldPos = mul(matWorld,vObjectPos).xyz;
	float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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
	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	//apply fog
	//float d = length(P);
	//float4 vWorldPos = (float4)mul(matWorld,vPosition);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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
	Out.RGBColor = half4(0.0h, 0.0h, 0.0h, 0.0h);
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
	half4 Color					: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
};

VS_OUTPUT_FONT_X vs_main_no_shadow(float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	VS_OUTPUT_FONT_X Out;

	Out.Pos = mul(matWorldViewProj, vPosition);

	//float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor + vLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	diffuse_light += saturate(dot(vWorldN, -vSunDir)) * vSunColor;
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_no_shadow(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	Output.RGBColor =  In.Color * tex_col;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_main_no_shadow_no_alpha(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSamplerNoFilter, In.Tex0);
  tex_col.a = 1.0h;
	INPUT_TEX_GAMMA(tex_col.rgb);
	Output.RGBColor =  In.Color * tex_col;
  //Output.RGBColor.a = 1.0f;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

PS_OUTPUT ps_simple_no_filtering(VS_OUTPUT_FONT_X In) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSamplerNoFilter, In.Tex0);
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
	Output.RGBColor.a = 1.0h;
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}



////////// Beaver Flag Shader
float CalcPennonAnimation(float3 Offset)
{ 
  const float curtime = (time_var * 9);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.x * 0.33)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcPennonVerticalAnimation(float3 Offset)
{ 
  const float curtime = (time_var * 9);
  
  return float(sin(curtime+Offset.z+(Offset.z-Offset.x))); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcFlagAnimation(float3 Offset)
{   
  const float curtime = (time_var * 4);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.x * 0.15)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcCTFPennonAnimation(float3 Offset)
{   
  const float curtime = (time_var * 8);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.y * 0.3)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float3 CalcSailAnimation(float3 Offset)
{   
    const float grandwave = sin(time_var * 0.2f);
    const float curtime = (time_var * 2.5);
    float xmul = (Offset.x * (vFloraWindStrength * 0.08f)); // 0.01
    float value = (sin(curtime+Offset.z+(Offset.y-Offset.x)) * xmul);
    value *= grandwave;
    return float3(value,value,value);
}

/////////////////////////


technique diffuse_no_shadow
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_no_shadow();
		PixelShader = compile PS_PROFILE ps_main_no_shadow();
	}
}
technique diffuse_no_shadow_no_alpha
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_no_shadow();
		PixelShader = compile PS_PROFILE ps_main_no_shadow_no_alpha();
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
	Output.RGBColor.a = 1.0h; //In.Color.a;
	Output.RGBColor.rgb = tex2D(FontTextureSampler, In.Tex0).rgb + In.Color.rgb;
	//	Output.RGBColor.rgb += 1.0f - In.Color.a;
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_font_outline(VS_OUTPUT_FONT In) 
{ 
	half4 sample = tex2D(FontTextureSampler, In.Tex0);
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;
	Output.RGBColor.a = (1.0h - sample.r) + sample.a;
	
	Output.RGBColor.rgb *= sample.a + 0.05h;
	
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
  Out.Tex0 = tc;
	Out.Depth = Out.Pos.z/ Out.Pos.w;

	return Out;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_SHADOWMAP Out;
	Out.Pos = mul(matWorldViewProj, vPosition);
  Out.Tex0 = tc;
  
	Out.Depth = Out.Pos.z/Out.Pos.w;
	
  float3 vScreenNormal = mul((float3x3)matWorldViewProj, vNormal); //normal in screen space
  Out.Depth -= vScreenNormal.z * (fShadowBias);

	return Out;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap_biased (float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_SHADOWMAP Out;
	Out.Pos = mul(matWorldViewProj, vPosition);
  Out.Tex0 = tc;
  
	Out.Depth = Out.Pos.z/Out.Pos.w;
	
  float3 vScreenNormal = mul((float3x3)matWorldViewProj, vNormal); //normal in screen space
  Out.Depth -= vScreenNormal.z * (fShadowBias);
  
  Out.Pos.z += 0.0025f;	//extra bias!

	return Out;
}

PS_OUTPUT ps_main_shadowmap(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	Output.RGBColor.a = tex2D(MeshTextureSampler, In.Tex0).a;
	Output.RGBColor.a -= 0.5h;
	clip(Output.RGBColor.a);
	
	Output.RGBColor.rgb = In.Depth;// + fShadowBias;

	return Output;
}
VS_OUTPUT_SHADOWMAP vs_main_shadowmap_light(uniform const bool skinning, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,
											float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	#ifdef USE_LIGHTING_PASS
		VS_OUTPUT_SHADOWMAP Out;
		
		
		float4 vObjectPos;
		if(skinning)	{	//STR_TODO: vNormal support!
			vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
		}
		else {
			vObjectPos = vPosition;
		}

		float far_clip = g_vPointLightPosXYZ_InvRadius[0].a;
	
		Out.Pos = mul(matWorldViewProj, vObjectPos);
		Out.Tex0 = tc;
		// Out.Depth = Out.Pos.z * far_clip;
		
		
		float4 vWorldPos = mul(matWorld, vPosition);
		float3 lightVec = far_clip * (g_vPointLightPosXYZ_InvRadius[0].xyz - vWorldPos); 
		Out.Depth = length(lightVec);
		
		float local_fShadowBias = fShadowBias * 50;
	//	if (1)
		//{
			float3 vScreenNormal = mul((float3x3)matWorldViewProj, vNormal); //normal in screen space
			Out.Depth -= vScreenNormal.z * local_fShadowBias;
		//}
		// else
		// {
			// Out.Depth -= local_fShadowBias;
		// }
	#else 
		INITIALIZE_OUTPUT(VS_OUTPUT_SHADOWMAP, Out);
	#endif


	return Out;
}
PS_OUTPUT ps_main_shadowmap_light(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	
	#ifdef USE_LIGHTING_PASS
		Output.RGBColor = In.Depth;
	#else 
		Output.RGBColor = half4(1,0,0,1);
	#endif
	
	return Output;
}
PS_OUTPUT ps_render_character_shadow(VS_OUTPUT_SHADOWMAP In)
{ 
	PS_OUTPUT Output;
	Output.RGBColor = 1.0h;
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

//STR_TODO: vertex shader degisebilir!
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
	float sample_start = tex2D(CharacterShadowTextureSampler, texCoord).r;
	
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
	
  float4 Color			    : COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	float4 SunLight				: TEXCOORD1;
	float3 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
  
  float  Fog                  : FOG;
};
VS_OUTPUT_CHARACTER_SHADOW vs_character_shadow (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_CHARACTER_SHADOW, Out);
	
	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;
	
  if (PcfMode != PCF_NONE)
	{
		//shadow mapping variables
		float3 vWorldN = normalize(mul((float3x3)matWorld, vNormal));

		float wNdotSun = max(-0.0001, dot(vWorldN, -vSunDir));
		Out.SunLight = ( wNdotSun) * vSunColor;

		float4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
  
	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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
		half sun_amount = 0.05h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		Output.RGBColor.a = saturate(blurred_read_alpha(In.Tex0) * In.Color.a * sun_amount);
	}
	Output.RGBColor.rgb = In.Color.rgb;
	//Output.RGBColor = float4(tex2D(CharacterShadowTextureSampler, In.Tex0).a, 0, 0, 1);

//	Output.RGBColor.a = 1.0f;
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
		half sun_amount = 0.05h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
	float4 Pos          : POSITION;
  
#if defined (SHADER_MODEL_3)
  // z carries the swell - how far this module's own wave has lifted the vertex, in the
  // units the depth is kept in - and w the distance along the shore the foam's strip is
  // painted against. The fade must NOT have the swell, which is why it rides here and
  // not inside Depth: the waterline is drawn against the resting water on purpose.
  float4 Tex0         : TEXCOORD0;
#else
  float2 Tex0         : TEXCOORD0;
#endif
  float4 PosWater		: TEXCOORD1;//position according to the water camera
	half3 CameraDir	: TEXCOORD2;//camera direction for bump
	half4 LightDir_Alpha	: TEXCOORD3;//light direction for bump
	half4 LightDif		: TEXCOORD4;//light diffuse for bump
	half4 projCoord 	: TEXCOORD5;
#if defined (SHADER_MODEL_3)
	// x is the depth, and yzw are the sun's shadow map coordinates riding in the
	// three components it was never using - the glint asks whether the sun reaches
	// this water, and this structure has no register to spare for the question.
	float4 Depth    	: TEXCOORD6;
#else
	half  Depth    	: TEXCOORD6; 
#endif
  
  float  Fog          : FOG;
#if defined (SHADER_MODEL_3)
	// The way to the camera in tangent space, deliberately NOT normalised: CameraDir beside
	// it is normalised first and interpolated after, which is accurate only while the
	// vertices are close together, and the outer water is hundreds of metres to a quad.
	// Tangent space is constant across flat water, so this offset is linear in the vertex
	// position and interpolates exactly.
	//
	// w is how open this water is - the calmness the engine bakes into the second vertex
	// colour for every module, which the foam uses as a gate. Zero is the carrying default.
	float4 ViewOffset	: TEXCOORD7;
#endif
};
VS_OUTPUT_WATER vs_main_water(uniform const bool mud_factor, float4 vPosition : POSITION, float3 vNormal : NORMAL, float4 vColor : COLOR, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL
#if defined (SHADER_MODEL_3)
									  // The engine bakes how calm this water is into the second vertex colour, for
									  // every module and whatever shaders it carries. Nothing here wrote it and
									  // nothing here needs to; it has simply never been read.
									  , float4 vCalmness : COLOR1
#endif
									  )
{
	VS_OUTPUT_WATER Out = (VS_OUTPUT_WATER) 0;

  // AON Water movement,
  //float4 origPosition = vPosition;
#if defined (SHADER_MODEL_3)
  // Declared out here because their wave is inside the branch below - and muddy water,
  // which that branch excludes, then correctly has no swell at all.
  float wave_height = 0.0f;
#endif
  if(!mud_factor) // Only for non muddy water.
  {  // values are:  1; Wave_speed  2; wave distance   3;  wave height.
   // vPosition.z += ((sin((time_var * 2.2)+((vPosition.z+(vPosition.y-vPosition.x)) * 0.5)))*0.14);
   #if defined (SHADER_MODEL_3)
	// Read around the module's own wave, never through it: the line below is theirs and
	// is not touched. The foam needs to know where the swell put the surface; the swell
	// does not need to know about the foam.
	float wse2_rest_z = vPosition.z;
#endif
   vPosition.z += ((sin((time_var * 2.2)+((vPosition.z+(vPosition.y-vPosition.x)) * 0.5)))*vWaterWindStrength);
#if defined (SHADER_MODEL_3)
	wave_height = vPosition.z - wse2_rest_z;
#endif
  }  

	Out.Pos = mul(matWorldViewProj, vPosition);
	//!Out.Pos = mul(matViewProj, vPosition);
  Out.Tex0.xy = tc + texture_offset.xy;
	
	Out.PosWater = mul(matWaterWorldViewProj, vPosition);

	half3 vWorldPos = (half3)mul(matWorld,vPosition);
	half3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);

	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	
	//float3 P = mul(matWorldView, origPosition).xyz; //position in view space

	half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	Out.CameraDir = mul(TBNMatrix, point_to_camera_normal);
#if defined (SHADER_MODEL_3)
	
	// The swell in the units the depth is kept in, so the surf runs up the beach and
	// back with it while the waterline fade stays on the resting water.
	Out.Tex0.z = wave_height * matWorldViewProj._m22 * far_clip_Inv;
	// And the distance along the shore the painted strip repeats against. A fixed
	// diagonal rather than a measured coast direction, which is what Native settled on.
	Out.Tex0.w = dot(vWorldPos.xy, float2(0.77f, 0.64f)) * WATER_FOAM_ALONG_SHORE;
	// Not normalised, and the calmness the engine baked riding in w.
	Out.ViewOffset = float4(mul(TBNMatrix, vCameraPos.xyz - vWorldPos.xyz), vCalmness.r);
#endif

	

//	Out.LightDif = 0; //vAmbientColor;
//	float totalLightPower = 0;

	//directional lights, compute diffuse color
	Out.LightDir_Alpha.xyz = mul(TBNMatrix, -vSunDir);
	Out.LightDif = vSunColor * vColor;
	//totalLightPower += length(vSunColor.xyz);
	
	Out.LightDir_Alpha.a = vColor.a;

	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	if(use_depth_effects) 
	{
		Out.projCoord.xy = (half2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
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
	
	half3 normal;
	if(!apply_depth)
	{
		normal = half3(0,0,1);
	}
  else
	{
		normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0.xy).ag - 1.0h);

		normal.z = sqrt(1.0h - dot(normal.xy, normal.xy));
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
		half2 rain_drift = vWse2WeatherDir * (time_var * WATER_RAIN_SPEED);

		half2 rain_a = tex2D(NormalTextureSampler, In.Tex0.xy * WATER_RAIN_SCALE
			+ rain_drift).ag;
		half2 rain_b = tex2D(NormalTextureSampler, In.Tex0.xy * (WATER_RAIN_SCALE * 1.37f)
			+ rain_drift * 1.6f).ag;

		normal.xy += (rain_a + rain_b - 1.0f) * vWse2Rain.x;
		normal = normalize(normal);
	}
#endif

	half NdotL = saturate(dot(normal, In.LightDir_Alpha.xyz));
	//float NdotL = saturate(dot(detail_normal, In.LightDir));
	
	//float3 scaledNormal = normalize(normal * float3(0.2f, 0.2f, 1.0f));
	//float light_amount = (0.1f + NdotL) * 0.6f;
	
	half3 vView = normalize(In.CameraDir);
	
	half4 tex;
	if(apply_depth)
	{
		tex = tex2D(ReflectionTextureSampler, (0.25h * normal.xy) + half2(0.5h + 0.5h * (In.PosWater.x / In.PosWater.w), 0.5h - 0.5h * (In.PosWater.y / In.PosWater.w)));
	}
	else
	{
		//for objects use env map (they use same texture register)
		tex = tex2D(EnvTextureSampler, (vView - normal).yx * 3.4h);
	}
	 INPUT_OUTPUT_GAMMA(tex.rgb);
	
	Output.RGBColor = 0.01h * NdotL * In.LightDif;
	if(mud_factor)
	{
	   Output.RGBColor *= 0.125h;
	}
	
	//float fresnel = saturate( 1 - dot(In.CameraDir + 0.45, normal) ) + 0.01;
	//fresnel = saturate(fresnel * 2);
	// Fresnel term
  float satval = (saturate(dot(vView, normal)));
  
	float fresnel = 1-satval;
  float origfreesnel = fresnel;
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);

	if(!apply_depth)
	{
		fresnel = min(fresnel, 0.01f);
	}
	if(mud_factor)
	{
		Output.RGBColor.rgb += lerp( tex.rgb* half3(0.105, 0.175, 0.160)*fresnel, tex.rgb, fresnel);
	}
	else
	{
		Output.RGBColor.rgb += (tex.rgb * fresnel);
	}
	Output.RGBColor.a = 1.0h - 0.3h * In.CameraDir.z;

	half vertex_alpha = In.LightDir_Alpha.a;
	Output.RGBColor.a *= vertex_alpha;
  
	if(mud_factor)
	{
		Output.RGBColor.a = 1.0h;
	}
    
	
	//static float3 g_cDownWaterColor = {12.0f/255.0f, 26.0f/255.0f, 36.0f/255.0f};
	//static float3 g_cUpWaterColor   = {33.0f/255.0f, 52.0f/255.0f, 77.0f/255.0f};
  half3 cWaterColor;
  if (apply_depth)
  {
    const half3 g_cDownWaterColor = mud_factor ? half3(4.5h/255.0h, 8.0h/255.0h, 6.0h/255.0h) : half3(1.0h/255.0h, 4.0h/255.0h, 6.0h/255.0h);
    const half3 g_cUpWaterColor   = mud_factor ? half3(5.0h/255.0h, 7.0h/255.0h, 7.0h/255.0h) : half3(1.0h/255.0h, 5.0h/255.0h, 10.0h/255.0h);
    
    cWaterColor = lerp( g_cUpWaterColor, g_cDownWaterColor, satval);
	}
	else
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
		Output.RGBColor.rgb += half3(0.022h, 0.02h, 0.005h) * origfreesnel;
	}
	
	
	if(apply_depth && use_depth_effects) {
	
		half depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
	
		half alpha_factor;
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
			half4 coord_start = In.projCoord; //float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.45 + 0.5f * (In.PosWater.y / In.PosWater.w));
			half4 coord_disto = coord_start;
			coord_disto.xy += (normal.xy * saturate(Output.RGBColor.w) * 0.1h);
			half depth_here = tex2D(DepthTextureSampler, coord_disto.xy).r;
			half4 refraction;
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
			Output.RGBColor.rgb = lerp(Output.RGBColor.rgb, refraction.rgb, /*0.145f * fog_fresnel_factor*/ saturate(1.0h - Output.RGBColor.w) * 0.55h);
			if(Output.RGBColor.a>0.1h)
			{
				Output.RGBColor.a *= 1.75h;
			}
			if(mud_factor)
			{
				Output.RGBColor.a *= 1.25h;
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
			sun_amount = GetSunAmount(PcfMode, In.Depth.yzw, In.Depth.yz * fShadowMapSize);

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
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE ps_main_water(false, true, false);
	}
}
technique watermap_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, false);
	}
}
technique watermap_mud
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
		PixelShader = compile PS_PROFILE ps_main_water(false, true, true);
	}
}
technique watermap_mud_high
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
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
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE ps_main_water(false, true, false, PCF_DEFAULT);
	}
}
technique watermap_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE_EXT ps_main_water(false, true, false, PCF_NVIDIA);
	}
}
technique watermap_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, false, PCF_DEFAULT);
	}
}
technique watermap_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(false);
		PixelShader = compile PS_PROFILE_EXT ps_main_water(true, true, false, PCF_NVIDIA);
	}
}
technique watermap_mud_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
		PixelShader = compile PS_PROFILE ps_main_water(false, true, true, PCF_DEFAULT);
	}
}
technique watermap_mud_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
		PixelShader = compile PS_PROFILE_EXT ps_main_water(false, true, true, PCF_NVIDIA);
	}
}
technique watermap_mud_high_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_water(true, true, true, PCF_DEFAULT);
	}
}
technique watermap_mud_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_water(true);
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
	
	if(use_hdr) 
  {	
		Output.RGBColor =  In.Color;
		Output.RGBColor *= tex2D(Diffuse2Sampler, In.Tex0);
		
		// expand to floating point.. (RGBE)
		half2 scaleBias = vSpecularColor.rg;//float2(vSpecularColor.x, vSpecularColor.y);
		
		//float exFactor16 = dot(tex2D(MeshTextureSampler, In.Tex0).rgb, 0.25);	//fake.
		half exFactor16 = tex2D(EnvTextureSampler, In.Tex0).r;
	//	half exFactor8 = floor(exFactor16*255)/255;
		Output.RGBColor.rgb *= exp2(exFactor16 * scaleBias.r + scaleBias.g);
		
		//Output.RGBColor.rgb = tex2D(EnvTextureSampler, In.Tex0);
		
	}else {
		//switch to old style
		Output.RGBColor =  In.Color;
		half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
		INPUT_TEX_GAMMA(tex_col.rgb);
		Output.RGBColor *= tex_col;
	}
	
	Output.RGBColor.a = 1.0h;
	
	//gamma correct?
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	if(In.Color.a == 0.0h)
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

	float3 P = vPosition.xyz; //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
	P.z *= 0.2f;
	float d = length(P);
	
	// Declared before the fog rather than after it, which is the only change this shader
	// needed: the height the air thickens below is a world height, and the line that works
	// one out already stood here - two lines too late.
	float4 vWorldPos = mul(matWorld,vPosition);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	Out.Color.a = (vWorldPos.z < -10.0f) ? 0.0h : 1.0h;
	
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
	
	half4 Color				: COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
  
  float  Fog				    : FOG;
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
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space


	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif */
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
       half4 vMaterialColorComb = vMaterialColor * vColor;
  
	Out.Color = (vMaterialColorComb * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColorComb;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	// float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	// float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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
	half3 vWorldN = normalize(mul((float3x3)matWorldOfInstance, vNormal)); //normal in world space

	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	if (UseSecondLight)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif
	 */
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
  half4 vMaterialColorComb = vMaterialColor * vColor;
  
	Out.Color = (vMaterialColorComb * diffuse_light);

	//shadow mapping variables
	float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColorComb;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
/* 	float4 P = mul(matView, vWorldPos); //position in view space
	float d = length(P.xyz); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}


PS_OUTPUT ps_main(VS_OUTPUT In, uniform const int PcfMode, uniform const bool use_blood)
{
	PS_OUTPUT Output;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	half sun_amount = 1.0h; 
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
		VertexShader = compile VS_PROFILE_EXT vs_main_Instanced(PCF_NVIDIA, false, WSE2_AGENT_BLOOD);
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
  
	half4 VertexColor			: COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	float4 SunLightDir			: TEXCOORD1;//sun light dir in pixel coordinates  // 4th var is the freesnel.
	half3 SkyLightDir			: TEXCOORD2;//light diffuse for bump
	//half4 PointLightDir		: TEXCOORD3;//light ambient for bump
  half2 ViewDir				: TEXCOORD3;
  half3 ShadowTexCoord		: TEXCOORD4;
	half2 ShadowTexelPos		: TEXCOORD5;
  
	float  Fog					: FOG;
};
VS_OUTPUT_BUMP vs_main_bump (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL, float4 vVertexColor : COLOR0, // float4 vPointLightDir : COLOR1,
                             uniform const bool use_parallaxmapping = false )
{
	INITIALIZE_OUTPUT(VS_OUTPUT_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Tex0 = tc;


	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	

	Out.SunLightDir.xyz = mul(TBNMatrix, -vSunDir);
  Out.SkyLightDir = mul(TBNMatrix, half3(0,0,1)); //STR_TEMP!?
	//Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
/* 	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
	Out.PointLightDir.rgb = 2.0h * vPointLightDir.rgb - 1.0h;
	Out.PointLightDir.a = vPointLightDir.a;
	#endif
	 */
	Out.VertexColor = vVertexColor;
	
	//STR: note that these are not in TBN space.. (used for fresnel only..) 
	half3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
	
  float fresnel = 1-(saturate(dot(vViewDir, vWorldN)));
  fresnel*=fresnel+0.1h;
  
  Out.SunLightDir.w = fresnel;
  
  // yay for TBN space
  if(use_parallaxmapping)
  {
    vViewDir = normalize(mul(TBNMatrix, vViewDir));
    // only return viewdir for parallax.
    Out.ViewDir = vViewDir.xy;
  }
  
	//Out.WorldNormal = vWorldN;
	//Out.WorldNormal = mul(TBNMatrix, Out.WorldNormal);
  
  if (PcfMode != PCF_NONE)
	{	
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
  
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}
PS_OUTPUT ps_main_bump( VS_OUTPUT_BUMP In, uniform const int PcfMode )
{ 
	PS_OUTPUT Output;
	
	half3 normal;// = (2.0h * tex2D(NormalTextureSampler, In.Tex0) - 1.0h);
	normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0h);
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

  half3 total_light = vAmbientColor.rgb;//In.LightAmbient;
	if (PcfMode != PCF_NONE)
	{
		half sun_amount = 0.03h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount))) * vSunColor.rgb;
	}
	else
	{
		total_light += saturate(dot(In.SunLightDir.xyz, normal.xyz)) * vSunColor.rgb;
	}
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
	
/* 	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * vPointLightColor.rgb;
	#endif */

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0h;
	Output.RGBColor *= vMaterialColor;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
	
	//	Output.RGBColor = saturate(Output.RGBColor);
	OUTPUT_GAMMA(Output.RGBColor.rgb);

	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_main_bump_simple( VS_OUTPUT_BUMP In, uniform const int PcfMode,
                               uniform const bool use_parallaxmapping = false )
{ 
	PS_OUTPUT Output;
	
  if (use_parallaxmapping)
  {
    float factor = (0.01f * vSpecularColor.x);
    float BIAS = (factor * -0.5f);//-0.02; 
    float SCALE = factor;//0.04;
    
    // Parallax with offset limiting, Using the normal blue channel to take slope information into account.
    float4 Normal = tex2D(NormalTextureSampler, In.Tex0);
    float h = Normal.a * SCALE + BIAS;
    In.Tex0.xy += h * Normal.z * In.ViewDir.xy; 
  }
	
	half3 normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0h);

	half sun_amount = 1.0h;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
  
  half3 total_light = vAmbientColor.rgb;//In.LightAmbient;
	total_light += ((saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount * sun_amount))) * vSunColor.rgb;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
/* 	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * vPointLightColor.rgb;
	#endif */

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0h;
	Output.RGBColor *= vMaterialColor;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor *= tex_col;
	Output.RGBColor *= In.VertexColor;
  
  // In.SunLightDir.w component is actually the freesnel passed from vertex shader :)
	Output.RGBColor.rgb *= max(0.6h,In.SunLightDir.w);
	
	Output.RGBColor.rgb = OUTPUT_GAMMA(Output.RGBColor.rgb);


	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}
PS_OUTPUT ps_main_bump_simple_multitex( VS_OUTPUT_BUMP In, uniform const int PcfMode,
                                        uniform const bool use_parallaxmapping = false )
{ 
	PS_OUTPUT Output;
	
  if (use_parallaxmapping)
  {
    float factor = (0.01f * vSpecularColor.x);
    float BIAS = (factor * -0.5f);//-0.02; 
    float SCALE = factor;//0.04;
    
    // Parallax with offset limiting, Using the normal blue channel to take slope information into account.
    float4 Normal = tex2D(NormalTextureSampler, In.Tex0);
    float h = Normal.a * SCALE + BIAS;
    In.Tex0.xy += h * Normal.z * In.ViewDir.xy; 
  }
  
	half4 multi_tex_col = tex2D(MeshTextureSampler, In.Tex0);
	half4 tex_col2 = tex2D(Diffuse2Sampler, In.Tex0 * uv_2_scale);
	
	//half4 multi_tex_col = tex_col;
	half inv_alpha = (1.0h - In.VertexColor.a);
	multi_tex_col.rgb *= inv_alpha;
	multi_tex_col.rgb += tex_col2.rgb * In.VertexColor.a;
	
	//!!
	INPUT_TEX_GAMMA(multi_tex_col.rgb);

	half3 normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0h);

	half sun_amount = 1.0h;
	if (PcfMode != PCF_NONE)
	{
		if (PcfMode == PCF_NVIDIA)
			sun_amount = saturate( 0.15h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos) );
		else
			sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);	//cannot fit 64 instruction
	}
  
  half3 total_light = vAmbientColor.rgb;//In.LightAmbient;
	total_light += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) * (sun_amount)) * vSunColor.rgb;
	
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
/* 	#ifndef USE_LIGHTING_PASS
		total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * vPointLightColor.rgb;
	#endif */

	Output.RGBColor.rgb = total_light.rgb;
	Output.RGBColor.a = 1.0h;
	//	Output.RGBColor *= vMaterialColor;
	
	Output.RGBColor *= multi_tex_col;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	//Output.RGBColor.a *= In.PointLightDir.a;	
  
  // In.SunLightDir.w component is actually the freesnel passed from vertex shader :)
	Output.RGBColor.rgb *= max(0.6h,In.SunLightDir.w);
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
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

technique dot3_high
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple(PCF_NONE);
	}
}
technique dot3_high_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple(PCF_DEFAULT);
	}
}
technique dot3_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_high, 0, 1, 0, 0, 0)

technique dot3_parallax
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump(PCF_NONE, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple(PCF_NONE, true);
	}
}
technique dot3_parallax_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump(PCF_DEFAULT, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple(PCF_DEFAULT, true);
	}
}
technique dot3_parallax_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_bump(PCF_NVIDIA, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple(PCF_NVIDIA, true);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_parallax, 0, 1, 0, 0, 0)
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

technique dot3_multitex_high
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NONE;
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple_multitex(PCF_NONE);
	}
}
technique dot3_multitex_high_SHDW
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_DEFAULT;
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple_multitex(PCF_DEFAULT);
	}
}
technique dot3_multitex_high_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = vs_main_bump_compiled_PCF_NVIDIA;
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple_multitex(PCF_NVIDIA);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_multitex_high, 0, 1, 0, 0, 0)

// Parallax
technique dot3_multitex_parallax
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump(PCF_NONE, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple_multitex(PCF_NONE, true);
	}
}
technique dot3_multitex_parallax_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_bump(PCF_DEFAULT, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_bump_simple_multitex(PCF_DEFAULT, true);
	}
}
technique dot3_multitex_parallax_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_bump(PCF_NVIDIA, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_bump_simple_multitex(PCF_NVIDIA, true);
	}
}
DEFINE_LIGHTING_TECHNIQUE(dot3_multitex_parallax, 0, 1, 0, 0, 0)
//---
struct VS_OUTPUT_ENVMAP_SPECULAR
{
	float4 Pos					: POSITION;
	
	half4 Color				: COLOR0;
  
	float4 Tex0					: TEXCOORD0;
  half3 vSpecular         : TEXCOORD1;
	half4 SunLight				: TEXCOORD2;
	half3 ShadowTexCoord		: TEXCOORD3;
	half2 ShadowTexelPos		: TEXCOORD4;
	
  float  Fog				    : FOG;
#if defined (SHADER_MODEL_3)
	// Which way this surface reflects, in world space. The sphere map coordinate beside it is built
	// in VIEW space, which is why the stock reflection never moves when a blade is turned: it does
	// not know where anything is. This does, and it is worked out in the vertex shader because the
	// direction varies smoothly and the camera is a uniform. The cosine between the normal and the
	// view rides in w for the Fresnel a later layer will want; it costs nothing.
	float4 WorldReflect			: TEXCOORD5;
#endif

};
VS_OUTPUT_ENVMAP_SPECULAR vs_envmap_specular(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_ENVMAP_SPECULAR, Out);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	
	if(false)//bUseMotionBlur)	//motion blur flag!?!
	{
		float4 vWorldPos1 = mul(matMotionBlur, vPosition);
		float3 delta_vector = vWorldPos1.xyz - vWorldPos.xyz;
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
  
	half3 relative_cam_pos = normalize(vCameraPos.xyz - vWorldPos.xyz);
	float2 envpos;
	half3 tempvec = relative_cam_pos - vWorldN;
	half3 vHalf = normalize(relative_cam_pos - vSunDir);
	float3 fSpecular = spec_coef * vSunColor.rgb * vSpecularColor.rgb * pow( saturate( dot( vHalf, vWorldN) ), fMaterialPower);
	Out.vSpecular = fSpecular;
	Out.vSpecular *= vColor.rgb;

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif */
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	//shadow mapping variables
	half wNdotSun = max(-0.0001f,dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLight.a = vColor.a;
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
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
	half3 vWorldN = normalize(mul((float3x3)matWorldOfInstance, vNormal));	
	
	
	if(false)//bUseMotionBlur)	//motion blur flag!?!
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
			moveDirection = normalize(vWorldPos1.xyz - vWorldPos.xyz);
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

	half3 relative_cam_pos = normalize(vCameraPos.xyz - vWorldPos.xyz);
	float2 envpos;
	half3 tempvec = relative_cam_pos - vWorldN;
	half3 vHalf = normalize(relative_cam_pos - vSunDir);
	float3 fSpecular = spec_coef * vSunColor.rgb * vSpecularColor.rgb * pow( saturate( dot( vHalf, vWorldN) ), fMaterialPower);
	Out.vSpecular = fSpecular;
	Out.vSpecular *= vColor.rgb;

	envpos.x = (tempvec.y);// + tempvec.x);
	envpos.y = tempvec.z;
	envpos += 1.0f;
	//   envpos *= 0.5f;

	Out.Tex0.zw = envpos;

#if defined (SHADER_MODEL_3)
	Out.WorldReflect = float4(reflect(-relative_cam_pos, vWorldN), saturate(dot(vWorldN, relative_cam_pos)));
#endif

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);


	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif */
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);
	//shadow mapping variables
	half wNdotSun = max(-0.0001h,dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	Out.SunLight.a = vColor.a;

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
/* 	float3 P = mul(matView, vWorldPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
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
	half4 texColor = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(texColor.rgb);
	
	half3 specTexture = tex2D(SpecularTextureSampler, In.Tex0.xy).rgb;
	half3 fSpecular = specTexture * In.vSpecular.rgb;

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
	half3 envColor = tex2D(EnvTextureSampler, In.Tex0.zw).rgb;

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
  
		half sun_amount = 0.1h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		half4 vcol = In.Color;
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
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight.rgb * sun_amount + 0.3h);
  }
  else
  {
		half4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular);
		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight.rgb + 0.3h);
  }
  
	 OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = 1.0h;
	
	if(false)//bUseMotionBlur)
		Output.RGBColor.a = In.SunLight.a;
		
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
	
	half2 spectex_Col = tex2D(SpecularTextureSampler, In.Tex0.xy).ag;
	half specTexture = dot(spectex_Col, spectex_Col) * 0.5;
	half3 fSpecular = specTexture * In.vSpecular.rgb;
	
	half4 texColor = saturate( (saturate(In.Color+0.5h)*specTexture)*2.0h+0.25h);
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
	half3 envColor = tex2D(EnvTextureSampler, In.Tex0.zw).rgb;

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
		half sun_amount = 0.1h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
		//		sun_amount *= sun_amount;
		half4 vcol = In.Color;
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
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight.rgb * sun_amount + 0.3h);
	}
	else
	{
		half4 vcol = In.Color;
		vcol.rgb += (In.SunLight.rgb + fSpecular);
		Output.RGBColor = (texColor * vcol);
		ENVMAP_TAKE_THE_REFLECTED_SHARE(Output.RGBColor.rgb);
		Output.RGBColor.rgb += ENVMAP_REFLECTION(In.SunLight.rgb + 0.3h);
	}

	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	Output.RGBColor.a = 1.0h;
	/*
	if(bUseMotionBlur)
		Output.RGBColor.a = In.SunLight.a;
	*/
	
	return Output;
}

//DEFINE_TECHNIQUES(envmap_specular_diffuse, vs_envmap_specular, ps_envmap_specular)
//DEFINE_TECHNIQUES(envmap_specular_diffuse_Instanced, vs_envmap_specular_Instanced, ps_envmap_specular)
DEFINE_TECHNIQUES(watermap_for_objects, vs_envmap_specular, ps_envmap_specular_singlespec)

//---
struct VS_OUTPUT_BUMP_DYNAMIC
{
	float4 Pos					: POSITION;
	float4 VertexColor			: COLOR0;
	float2 Tex0					: TEXCOORD0;
/* 	#ifndef USE_LIGHTING_PASS
	float3 vec_to_light_0		: TEXCOORD1;
	float3 vec_to_light_1		: TEXCOORD2;
	float3 vec_to_light_2		: TEXCOORD3;
	#endif */
	//    float4 vec_to_light_3		: TEXCOORD4;
	//    float4 vec_to_light_4		: TEXCOORD5;
	//    float4 vec_to_light_5		: TEXCOORD6;
	//    float4 vec_to_light_6		: TEXCOORD7;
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

/* 	#ifndef USE_LIGHTING_PASS
	float3 point_to_light = vLightPosDir[iLightIndices[0]]-vWorldPos.xyz;
	Out.vec_to_light_0.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[1]]-vWorldPos.xyz;
	Out.vec_to_light_1.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[2]]-vWorldPos.xyz;
	Out.vec_to_light_2.xyz =  mul(TBNMatrix, point_to_light);
	#endif
	 */
   	Out.VertexColor = vVertexColor;

   //apply fog
/*    float3 P = mul(matWorldView, vPosition).xyz; //position in view space
   float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
   CLAMP_COLOR_OUTPUT(Out.VertexColor);
   return Out;
}
PS_OUTPUT ps_main_bump_interior( VS_OUTPUT_BUMP_DYNAMIC In)
{ 
    PS_OUTPUT Output;
    
    float4 total_light = vAmbientColor;//In.LightAmbient;
    

/* 	#ifndef USE_LIGHTING_PASS
	float3 normal;
	normal.xy = (2.0f * tex2D(NormalTextureSampler, In.Tex0).ag - 1.0f);
	normal.z = sqrt(1.0f - dot(normal.xy, normal.xy));
 
//	float3 abs_min_vec_to_light = float3(100000, 100000, 100000);
    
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
	#endif */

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
/* 	#ifndef USE_LIGHTING_PASS
	float3 vec_to_light_0		: TEXCOORD1;
	float3 vec_to_light_1		: TEXCOORD2;
	float3 vec_to_light_2		: TEXCOORD3;
	#endif */
	float3 ViewDir				: TEXCOORD1;
	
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

/* 	#ifndef USE_LIGHTING_PASS
	float3 point_to_light = vLightPosDir[iLightIndices[0]]-vWorldPos.xyz;
	Out.vec_to_light_0.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[1]]-vWorldPos.xyz;
	Out.vec_to_light_1.xyz =  mul(TBNMatrix, point_to_light);
	point_to_light = vLightPosDir[iLightIndices[2]]-vWorldPos.xyz;
	Out.vec_to_light_2.xyz =  mul(TBNMatrix, point_to_light);
	#endif */
	
	Out.VertexColor = vVertexColor;
	
	float3 viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
	Out.ViewDir =  mul(TBNMatrix, viewdir);

	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}

//uses standart-style normal maps
PS_OUTPUT ps_main_bump_interior_new( VS_OUTPUT_BUMP_DYNAMIC_NEW In, uniform const bool use_specularmap ) //ps_main_bump_interior with std normalmaps
{ 
	PS_OUTPUT Output;
	
	float4 total_light = vAmbientColor;

	//STR_TODO: effective lights!

/* 	#ifndef USE_LIGHTING_PASS
	float3 normal = 2.0f * tex2D(NormalTextureSampler, In.Tex0).rgb - 1.0f;
	
	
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
	#endif */
	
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
/* 		float4 light0_specColor = vLightDiffuse[ iLightIndices[0] ] * LD_0;
		float3 vHalf_0 = normalize( In.ViewDir + L_0 );
		fSpecular = light0_specColor * pow( saturate(dot(vHalf_0, normal)), fMaterialPower); */
		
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
  
	half4 VertexColor			: COLOR0;
	#ifdef INCLUDE_VERTEX_LIGHTING 
	half3 VertexLighting		: COLOR1;
	#endif
	
	float4 Tex0					: TEXCOORD0;
#if defined (SHADER_MODEL_3)
	// The fourth component of each of these three carries the world normal, which the sky
	// cube's ambient needs per pixel and which has nowhere else to ride: all ten input
	// registers are spent, and Tex0.zw - where Native puts it - is taken here by the
	// environment map's coordinate. Written in the same if (use_bumpmap) branch that writes
	// the vectors and read only there.
	half4 SunLightDir			: TEXCOORD1;
	half4 SkyLightDir			: TEXCOORD2;
	half4 ViewDir				: TEXCOORD3;
#else
	half3 SunLightDir			: TEXCOORD1;
	half3 SkyLightDir			: TEXCOORD2;
	half3 ViewDir				: TEXCOORD3;
#endif
  half3 ShadowTexCoord		: TEXCOORD4;
	half2 ShadowTexelPos		: TEXCOORD6;
#if defined (SHADER_MODEL_3)
	// Where this vertex sits in the skeleton's bind pose, for the blood decals.
	// A register rather than three spare .w, and the reason is precision: this
	// module writes its interpolators in half, and the components left over in
	// them are half too, while a position wants a float. TEXCOORD7 is free here
	// because the module commented its baked lamp channel out - and taking it
	// puts the structure at eleven vertex outputs of eleven and ten pixel inputs
	// of ten, which is the last of both. What is left after this is the .w of
	// ShadowTexCoord, of ShadowTexelPos and of WorldPos.
	float3 BindPos				: TEXCOORD7;
#endif
  /*     #ifndef USE_LIGHTING_PASS 
	half4 PointLightDir		: TEXCOORD7;
	#endif */
  
  float  Fog					: FOG;
#if defined (SHADER_MODEL_3)
	// Where this pixel is, which the sky highlight needs and nothing here carried:
	// the direction a surface mirrors is the camera and the point, and the point was
	// missing. Written at the end of each vertex shader because two of the three move
	// the position afterwards for the flag wave.
	float3 WorldPos				: TEXCOORD5;
#endif
};

VS_OUTPUT_STANDART vs_main_standart (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, uniform const int flagwave_type, uniform const bool use_envmap,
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
	Out.BindPos = bindPos;
#endif
	
	float4 vObjectPos;
	half3 vObjectN, vObjectT, vObjectB;
	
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
      
      // If the object is upside down, reverse the binormal or you will see edges in the rigged model.
      float3 crossy = cross(vNormal,vTangent);
      float dotty = dot(crossy,vBinormal);
			if(dotty < 0.0f) {
				vObjectB = -vObjectB;
			}
    }
	}
	else 
  {
    if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
      float4 orgPos = vPosition;
      half sideval = 0;
      float4 Position1;
      float4 Position2;
      float4 nextPos = orgPos;
      for(int p=1;p<3;p++)
      {
        if(p == 2)
        {
          nextPos.x = orgPos.x;
          nextPos.y -= 0.05f;
        }
        else
          nextPos.x += 0.05f;					
            
        if(p == 1)
        {
          Position1 = nextPos;
        }
        if(p == 2)
        {
          Position2 = nextPos;
        }
      }
      if (flagwave_type == 1)
      {
        sideval = vNormal.z;
        vPosition.z += CalcPennonAnimation(vPosition.xyz);
        Position1.z += CalcPennonAnimation(Position1.xyz);
        Position2.z += CalcPennonAnimation(Position2.xyz);
      }
      else if (flagwave_type == 2)
      {
        sideval = -vNormal.y;
        vPosition.y += CalcFlagAnimation(vPosition.xyz);
        Position1.y += CalcFlagAnimation(Position1.xyz);
        Position2.y += CalcFlagAnimation(Position2.xyz);
      }
      else if (flagwave_type == 3)
      {
        sideval = vNormal.z;
        vPosition.xyz += CalcSailAnimation(vPosition.xyz);
        Position1.xyz += CalcSailAnimation(Position1.xyz);
        Position2.xyz += CalcSailAnimation(Position2.xyz);
      }
      else if (flagwave_type == 4)
      {
        sideval = -vNormal.x;
        vPosition.x += CalcCTFPennonAnimation(vPosition.xyz);
        Position1.x += CalcCTFPennonAnimation(Position1.xyz);
        Position2.x += CalcCTFPennonAnimation(Position2.xyz);
      }
      else if (flagwave_type == 5)
      {
     //   sideval = vNormal.x;
        vPosition.x += (CalcPennonVerticalAnimation(vPosition.xyz) * (tc.x * 0.6));
     //   Position1.x += (CalcPennonVerticalAnimation(Position1.xyz) * (tc.x * 0.6));
     //   Position2.x += (CalcPennonVerticalAnimation(Position2.xyz) * (tc.x * 0.6));
      }
      
      // Calculate a new normal for the combined positions
      if (flagwave_type != 5)
      {
        vNormal = cross(Position1.xyz-vPosition.xyz,Position2.xyz-vPosition.xyz);
      }
      
      if (flagwave_type == 2)
      {
        vNormal.y += 1; // flags are rotated down so fix it with a simple half rotate up.
      }
      else if (flagwave_type == 4)
      {
        vNormal.x += 1; // flags are rotated down so fix it with a simple half rotate up.
      }
      
      // If the flag is opposite side then reverse normal
      if(sideval>0) 
        vNormal=-vNormal;
    }

		vObjectPos = vPosition;
		
		vObjectN = vNormal;
									
		if(use_bumpmap)
		{
      vObjectT = vTangent;
      vObjectB = vBinormal;
		}
    
	}
	
	float4 vWorldPos = mul(matWorld, vObjectPos);
	half3 vWorldN = normalize(mul((half3x3)matWorld, vObjectN));	
	
	const bool use_motion_blur = false;// bUseMotionBlur && (!use_skinning);
	
	if(use_motion_blur)	//motion blur flag!?!
	{
    float4 vWorldPos1 = mul(matMotionBlur, vObjectPos);
    half3 moveDirection = normalize(vWorldPos1.xyz - vWorldPos.xyz);
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.1f) ? 1 : 0;

		float y_factor = saturate(vObjectPos.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

		float start_alpha = 1.1f;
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
	
	half3 viewdir;
	if(use_bumpmap)
	{
		half3 vWorld_binormal = normalize(mul((half3x3)matWorld, vObjectB));
		half3 vWorld_tangent  = normalize(mul((half3x3)matWorld, vObjectT));
		half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		//Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
		// The axis retail never finished: the real line sat commented out beside this
		// one, with its author's own question mark against it. Off, and under shader
		// model 2, this is retail to the bit.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, half3(0,0,1));
#else
		Out.SkyLightDir.xyz = mul(TBNMatrix, half3(0,0,1)); //STR_TEMP!?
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
		Out.VertexLighting = calculate_point_lights_diffuse_ex_1(vWorldPos.xyz, vWorldN, false).rgb;
		#endif
		
/* 		#ifndef USE_LIGHTING_PASS 
		const int effective_light_index = iLightIndices[0];
		half3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
		
		half LD = dot(point_to_light, point_to_light);
		Out.PointLightDir.a = saturate(1.0h/LD);	//prevent bloom for 1 meters
		#endif */
		
	  viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz =  mul(TBNMatrix, viewdir);
		
    // Why the bloody hell? it gets overwritten anyway.
/* 		#ifndef USE_LIGHTING_PASS
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
		#endif */
	}
	else {

		Out.VertexColor = vVertexColor;
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false).rgb;
		#endif
		
    viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz = viewdir;
		
		Out.SunLightDir.xyz = vWorldN;
// 		#ifndef USE_LIGHTING_PASS
		//Out.SkyLightDir.xyz = half3(0,0,1);// -vSkyLightDir;//calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, false).xyz;
	//	#endif 
	}
	Out.VertexColor.a *= vMaterialColor.a;

  if (use_envmap)
  {
    half2 envpos;
    half3 tempvec = viewdir - vWorldN;

    envpos.x = (tempvec.y);// + tempvec.x);
    envpos.y = tempvec.z;
    envpos += 1.0h;
    //   envpos *= 0.5f;

    Out.Tex0.zw = envpos;
	}

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
    if (PcfMode != PCF_NVIDIA)
    {
		  Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
    }
		//shadow mapping variables end
	}
		
	//apply fog
/* 	float3 P = mul(matWorldView, vOrigPos).xyz; //position in view space
	float d = length(P); */
  
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
  Out.Fog = get_fog_amount_new(d, vWorldPos.z);
    
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_COLOR_OUTPUT(Out.VertexLighting);
#endif
#if defined (SHADER_MODEL_3)
	Out.WorldPos = vWorldPos.xyz;
#endif

	return Out;
}


VS_OUTPUT_STANDART vs_main_standart_Instanced (uniform const int PcfMode, uniform const bool use_bumpmap, uniform const bool use_skinning, uniform const int flagwave_type, uniform const bool use_envmap,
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
	Out.BindPos = bindPos;
#endif
	
	float4 vObjectPos;
	half3 vObjectN, vObjectT, vObjectB;
	
	if(use_skinning) {
		//no skinned instancing support yet!
		GIVE_ERROR_HERE_VS;
	}
	else {
    float4 orgPos = vPosition;
    
    if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
      half sideval = 0;
      float4 Position1;
      float4 Position2;
      float4 nextPos = orgPos;
      for(int p=1;p<3;p++)
      {
        if(p == 2)
        {
          nextPos.x = orgPos.x;
          nextPos.y -= .05;
        }
        else
          nextPos.x += .05;					
            
        if(p == 1)
        {
          Position1 = nextPos;
        }
        if(p == 2)
        {
          Position2 = nextPos;
        }
      }
      if (flagwave_type == 1)
      {
        sideval = vNormal.z;
        vPosition.z += CalcPennonAnimation(vPosition.xyz);
        Position1.z += CalcPennonAnimation(Position1.xyz);
        Position2.z += CalcPennonAnimation(Position2.xyz);
      }
      else if (flagwave_type == 2)
      {
        sideval = -vNormal.y;
        vPosition.y += CalcFlagAnimation(vPosition.xyz);
        Position1.y += CalcFlagAnimation(Position1.xyz);
        Position2.y += CalcFlagAnimation(Position2.xyz);
      }
      else if (flagwave_type == 3)
      {
        sideval = vNormal.z;
        vPosition.xyz += CalcSailAnimation(vPosition.xyz);
        Position1.xyz += CalcSailAnimation(Position1.xyz);
        Position2.xyz += CalcSailAnimation(Position2.xyz);
      }
      else if (flagwave_type == 4)
      {
        sideval = -vNormal.x;
        vPosition.x += CalcCTFPennonAnimation(vPosition.xyz);
        Position1.x += CalcCTFPennonAnimation(Position1.xyz);
        Position2.x += CalcCTFPennonAnimation(Position2.xyz);
      }
      else if (flagwave_type == 5)
      {
       // sideval = vNormal.x;
        vPosition.x += (CalcPennonVerticalAnimation(vPosition.xyz) * (tc.x * 0.6));
      //  Position1.x += (CalcPennonVerticalAnimation(Position1.xyz) * (tc.x * 0.6));
       // Position2.x += (CalcPennonVerticalAnimation(Position2.xyz) * (tc.x * 0.6));
      }
      
      // Calculate a new normal for the combined positions
      if (flagwave_type != 5)
      {
        vNormal = cross(Position1.xyz-vPosition.xyz,Position2.xyz-vPosition.xyz);
      }
      
      if (flagwave_type == 2)
      {
        vNormal.y += 1; // flags are rotated down so fix it with a simple half rotate up.
      }
      else if (flagwave_type == 4)
      {
        vNormal.x += 1; // flags are rotated down so fix it with a simple half rotate up.
      }
      
      // If the flag is opposite side then reverse normal
      if(sideval>0) 
        vNormal=-vNormal;
    }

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
	half3 vWorldN = normalize(mul((half3x3)matWorldOfInstance, vObjectN));	
	
	
	const bool use_motion_blur = false;// bUseMotionBlur && (!use_skinning);
	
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
			moveDirection = normalize(vWorldPos1.xyz - vWorldPos.xyz);
		}
		
		   
		float delta_coefficient_sharp = (dot(vWorldN, moveDirection) > 0.1f) ? 1 : 0;

		float y_factor = saturate(vObjectPos.y+0.15);
		vWorldPos = lerp(vWorldPos, vWorldPos1, delta_coefficient_sharp * y_factor);

		float delta_coefficient_smooth = saturate(dot(vWorldN, moveDirection) + 0.5f);

	//	float extra_alpha = 0.1f;
		float start_alpha = 1.1f;
		float end_alpha = start_alpha - 1.8f;
		float alpha = saturate(lerp(start_alpha, end_alpha, delta_coefficient_smooth));
		vVertexColor.a = saturate(0.5f - vObjectPos.y) + alpha + 0.25;
	}
	
	
	//-- Out.Pos = mul(matWorldViewProj, vObjectPos);
//    Out.Pos = mul(matViewProj, vWorldPos);
	
/*   if (flagwave_type > 0)
  {
    Out.Pos = mul(matWorldOfInstance, vPosition);
    Out.Pos = mul(matViewProj, Out.Pos);
  }
  else */
    Out.Pos = mul(matViewProj, vWorldPos);
  
	Out.Tex0.xy = tc;
	
	half3 viewdir;
	if(use_bumpmap)
	{
		half3 vWorld_binormal = normalize(mul((half3x3)matWorldOfInstance, vObjectB));
		half3 vWorld_tangent  = normalize(mul((half3x3)matWorldOfInstance, vObjectT));
		half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		//Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
		// The axis retail never finished: the real line sat commented out beside this
		// one, with its author's own question mark against it. Off, and under shader
		// model 2, this is retail to the bit.
#if defined (SHADER_MODEL_3)
		Out.SkyLightDir.xyz = bDirectionalAmbient ? mul(TBNMatrix, -vSkyLightDir) : mul(TBNMatrix, half3(0,0,1));
#else
		Out.SkyLightDir.xyz = mul(TBNMatrix, half3(0,0,1)); //STR_TEMP!?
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
		Out.VertexLighting = calculate_point_lights_diffuse_ex_1(vWorldPos.xyz, vWorldN, false).rgb;
		#endif
		
/* 		#ifndef USE_LIGHTING_PASS 
		const int effective_light_index = iLightIndices[0];
		half3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
		
		half LD = dot(point_to_light, point_to_light);
		Out.PointLightDir.a = saturate(1.0h/LD);	//prevent bloom for 1 meters
		#endif */
		
	  viewdir = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz =  mul(TBNMatrix, viewdir);
		
    // Why in hell?
/* 		#ifndef USE_LIGHTING_PASS
		if (PcfMode == PCF_NONE)
		{
			Out.ShadowTexCoord = calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, true);
		}
		#endif */
	}
	else {

		Out.VertexColor = vVertexColor;
		#ifdef INCLUDE_VERTEX_LIGHTING
		Out.VertexLighting = calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false).rgb;
		#endif
		
		viewdir =  normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.ViewDir.xyz = viewdir;
    
		Out.SunLightDir.xyz = vWorldN;
 		//#ifndef USE_LIGHTING_PASS
		//Out.SkyLightDir.xyz = half3(0,0,1);//-vSkyLightDir;//calculate_point_lights_specular(vWorldPos, vWorldN, viewdir, false);
		//#endif
	}

	Out.VertexColor.a *= vMaterialColor.a;
	
  if (use_envmap)
  {
    half2 envpos;
    half3 tempvec = viewdir - vWorldN;

    envpos.x = (tempvec.y);// + tempvec.x);
    envpos.y = tempvec.z;
    envpos += 1.0h;
    //   envpos *= 0.5f;

    Out.Tex0.zw = envpos;
	}
  

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
	//	Out.ShadowTexCoord.w = 1.0h;
  if (PcfMode != PCF_NVIDIA)
    {
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
    }
		//shadow mapping variables end
	}
	
	//apply fog
/* 	float3 P = mul(matView, vWorldPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_COLOR_OUTPUT(Out.VertexLighting);
#endif
#if defined (SHADER_MODEL_3)
	Out.WorldPos = vWorldPos.xyz;
#endif

	return Out;
}


PS_OUTPUT ps_main_standart ( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
									uniform const bool use_bumpmap, uniform const bool use_specularfactor, 
									uniform const bool use_specularmap, uniform const bool ps2x, 
									uniform const bool use_aniso, uniform const bool terrain_color_ambient = true, 
                  uniform const bool use_envmap = false, uniform const bool use_coloredspecmap = false,
                  uniform const int parallaxmapping_type = 0)
{ 
	PS_OUTPUT Output;
  
  if (parallaxmapping_type > 0)
  {
    float factor = (0.01f * vSpecularColor.x);
    float BIAS = (factor * -0.5f);//-0.02; 
    float SCALE = factor;//0.04;
    float3 View = normalize(In.ViewDir);
    
    /*if (parallaxmapping_type == 1)
    {
    // This is the usual way to do paralax (with offset limit)
    float h = tex2D(NormalTextureSampler, In.Tex0).a * SCALE + BIAS;
    In.Tex0.xy += h * View.xy; 
    }*/
    
    if (parallaxmapping_type == 1)
    {
      // Using the normal blue channel to take slope information into account.
      float4 Normal = tex2D(NormalTextureSampler, In.Tex0);
      float h = Normal.a * SCALE + BIAS;
      In.Tex0.xy += h * Normal.z * View.xy;  
    }
    
    // But we combine all of these with the itterations method 
    // creating more depth and less artifacts, although not a safe method.
    // Since it is just luck to get it right, it is only a texture call per itteration.
    // Which performance wise is nice, but chances are it hits the wrong pixel. (who cares :P)
    if (parallaxmapping_type == 2)
    {
      const int ITERS = 3; // 3 itterations.
      
      float3 uvh = float3(In.Tex0.xy, 0.0f);
      for(int i = 0; i < ITERS; i++) 
      {
        float4 Normal = tex2D(NormalTextureSampler, uvh.xy);
        float h = Normal.a * SCALE + BIAS;
        uvh += (h - uvh.z) * Normal.z * View;
      }
      
      In.Tex0.xy = uvh.xy;
    }
  }

 	half3 normal = use_bumpmap ? (2.0h * tex2D(NormalTextureSampler, In.Tex0.xy).xyz - 1.0h) : In.SunLightDir.rgb;

/*   half sun_amount;// = 1.0h;
  if (PcfMode != PCF_NONE)
  {
    if ((PcfMode == PCF_NVIDIA) || ps2x)
    {
      if (PcfMode == PCF_NVIDIA)
      {
        sun_amount = (0.05h + GetSunAmountNvidia(In.ShadowTexCoord));
      }
      else
      {
        sun_amount = (0.05h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos));
      }
    }
    else
    {
      sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
    }
  }
  else
  { 
    sun_amount = 1.0h;
  } */
	
  half sun_amount = (PcfMode != PCF_NONE) ? ( ((PcfMode == PCF_NVIDIA) || ps2x)	? 
                                                 ((PcfMode == PCF_NVIDIA) ? GetSunAmountNvidia(In.ShadowTexCoord) : GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos))  // 0.05h + 
                                               : GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos)
                                            ) 
                                          : 1.0h; 
  half4 sum_ammount_color_mul = vSunColor * sun_amount;
		
	//define ambient term:
	const uint ambientTermType = ( terrain_color_ambient && (ps2x || !use_specularfactor) ) ? 1 : 0;
	const half3 DirToSky = use_bumpmap ? In.SkyLightDir : half3(0.0h, 0.0h, 1.0h);
	half3 total_light = get_ambientTerm(ambientTermType, normal, DirToSky, sun_amount, ((use_bumpmap) ? In.SunLightDir.xyz : -vSunDir), STANDART_WORLD_NORMAL(In, use_bumpmap));
	
	
	half3 aniso_specular;
  
  if(use_aniso)
  {
    aniso_specular = calculate_hair_specular(normal, float3(0,1,0), ((use_bumpmap) ?  In.SunLightDir.xyz : -vSunDir), In.ViewDir.xyz, In.Tex0.xy);
	}
  
	if( use_bumpmap) 
	{ 
    if (use_aniso)
    {
	  	total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + aniso_specular) * sum_ammount_color_mul.rgb;
    }
    else
    {
      total_light.rgb += (saturate(dot(In.SunLightDir.xyz, normal.xyz))) * sum_ammount_color_mul.rgb;
    }
	
		if(ps2x || !use_specularfactor) {
			total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		if(ps2x || !use_specularfactor || (PcfMode == PCF_NONE))
		{
			total_light.rgb += In.VertexLighting;
		}
		#endif
		
/* 		#ifndef USE_LIGHTING_PASS 
			half light_atten = In.PointLightDir.a;
			const int effective_light_index = iLightIndices[0];
			total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index].rgb  * light_atten);
		#endif */
	}
	else 
  {
    if (use_aniso)
    {
		  total_light.rgb += (saturate(dot(-vSunDir, normal.xyz)) + aniso_specular) * sum_ammount_color_mul.rgb;
		}
    else
    {
      total_light.rgb += (saturate(dot(-vSunDir, normal.xyz))) * sum_ammount_color_mul.rgb;
    }
    
		if(ambientTermType != 1 && !ps2x) {
			total_light += saturate(dot(-vSkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
		}
		#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
		#endif
	}

  Output.RGBColor.rgb = (PcfMode != PCF_NONE) ? total_light.rgb : min(total_light.rgb, 2.0h);
		
	// Output.RGBColor.rgb = total_light.rgb;	//saturate?
	Output.RGBColor.rgb *= vMaterialColor.rgb;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);

 // clip(tex_col.a - 0.05h);

	Output.RGBColor.rgb *= tex_col.rgb;
	Output.RGBColor.rgb *= In.VertexColor.rgb;
	
	#if defined (SHADER_MODEL_3)
	// Declared out here so the debug view at the end of the shader can reach it. Zero on
	// a surface with no specular term at all, which is the right answer for that surface.
	float3 sky_specular = 0;
#endif

	//add specular terms 
	if(use_specularfactor) {
		half4 fSpecular = 0;
              
		half4 specColor = 0.1 * spec_coef * vSpecularColor;
		// What the map says before the material scales it, kept because the sky highlight
		// below asks a question of it that nothing else does: whether this pixel is metal.
		half specLevel = 1.0h;
		if(use_specularmap) 
    {
      // if(use_coloredspecmap)
      // {
        // half4 spec_tex_factor = tex2D(SpecularTextureSampler, In.Tex0); // get all colors from the specmap
        // specColor *= spec_tex_factor;   
      // }
      // else
      // {
      half spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb, 0.33);	//get more precision from specularmap

      specLevel = spec_tex_factor;

      if(use_coloredspecmap)
      {
        half4 exponential = (specColor * 16.5);
        specColor = (Output.RGBColor * spec_tex_factor) * exponential;
      }
      else
      {
        specColor *= spec_tex_factor;
      }
        
      //}
		}
		else //if(use_specular_alpha)	//is that always true?
		{
			specLevel = tex_col.a;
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

		half4 sun_specColor = specColor * sum_ammount_color_mul;
    
		//sun specular
		half3 vHalf = normalize( In.ViewDir.xyz + ((use_bumpmap) ?  In.SunLightDir : -vSunDir) );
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

		
    // If envmap then add the envmap texture onto the specmap part
    if (use_envmap)
    {
      half3 envColor = tex2D(EnvTextureSampler, In.Tex0.zw).rgb; // use .zw from the tex for the position of envmap
      if(use_coloredspecmap)
      {
        fSpecular.rgb += (specColor.rgb * envColor) * 0.039;
      }
      else
      {
        fSpecular.rgb += (specColor.rgb * envColor) * 0.035;
      }
    }
    
    if(PcfMode != PCF_DEFAULT)	//we have 64 ins limit 
		{
			fSpecular *= In.VertexColor;
		}
		
		if(use_bumpmap) 
		{
/* 			if(PcfMode == PCF_NONE)	//add point lights' specular color for indoors
			{
				fSpecular.rgb += specColor * In.ShadowTexCoord.rgb;	//ShadowTexCoord => point lights specular! (calculate_point_lights_specular)
			} */
			
			//add more effects for ps2a version:
			if(ps2x || (PcfMode == PCF_NONE)) {
			
/* 				#ifndef USE_LIGHTING_PASS 
				//effective point light specular
				half light_atten = In.PointLightDir.a;
				const int effective_light_index = iLightIndices[0];
				half4 light_specColor = specColor * vLightDiffuse[effective_light_index] * (light_atten * 0.5); 	//dec. spec term to remove "effective light change" artifacts
				vHalf = normalize( In.ViewDir.xyz + In.PointLightDir.xyz );
				fSpecular += light_specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower);
				#endif */
			}
		}
/* 		else
		{
			fSpecular.rgb += specColor * In.SkyLightDir * 0.1;	//SkyLightDir-> holds lights specular color (calculate_point_lights_specular)
		} */
    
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
		float3 bindPos = In.BindPos;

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


PS_OUTPUT ps_main_standart_old_good( VS_OUTPUT_STANDART In, uniform const int PcfMode, uniform const bool use_specularmap, uniform const bool use_aniso )
{
	PS_OUTPUT Output;
	
	
	half sun_amount = 1.0h;
	if (PcfMode != PCF_NONE)
	{
		sun_amount = 0.03h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}

	half3 normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0.xy).xyz - 1.0h);
	
	//define ambient term:
	const half3 DirToSky = In.SkyLightDir;
	half3 total_light = get_ambientTerm(1, normal, DirToSky, sun_amount, In.SunLightDir.xyz, STANDART_WORLD_NORMAL(In, true));
	
	half4 specColor = vSunColor * (vSpecularColor*0.1);
	if(use_specularmap) {
	  half spec_tex_factor = dot(tex2D(SpecularTextureSampler, In.Tex0.xy).rgb,0.33);	//get more precision from specularmap
		specColor *= spec_tex_factor;
	}
	
	half3 vHalf = normalize(In.ViewDir.xyz + In.SunLightDir);
	half4 fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower); // saturate(dot(In.SunLightDir, normal));
	
	
	if(use_aniso) {
	  half3 tangent_ = half3(0,1,0);
		fSpecular.rgb += calculate_hair_specular(normal, tangent_, In.SunLightDir, In.ViewDir.xyz, In.Tex0.xy);
	}
	else {
		fSpecular.rgb *= spec_coef;
	}
	
		
	total_light += (saturate(dot(In.SunLightDir.xyz, normal.xyz)) + fSpecular.rgb) * sun_amount * vSunColor.rgb;
	total_light += saturate(dot(In.SkyLightDir.xyz, normal.xyz)) * vSkyLightColor.rgb;
	
	
/* 	#ifndef USE_LIGHTING_PASS 
	half light_atten = In.PointLightDir.a;
	const int effective_light_index = iLightIndices[0];
	total_light += saturate(dot(In.PointLightDir.xyz, normal.xyz)) * vLightDiffuse[effective_light_index].rgb  * light_atten;
	#endif */
	
	#ifdef INCLUDE_VERTEX_LIGHTING
		total_light.rgb += In.VertexLighting;
	#endif
	

	Output.RGBColor.rgb = total_light.rgb; //saturate(total_light.rgb);	//false!
	Output.RGBColor.a = 1.0h;
	Output.RGBColor *= vMaterialColor;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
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
		float3 bindPos = In.BindPos;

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

										
#define DEFINE_STANDART_TECHNIQUE(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor, flagwave_type, use_coloredspecmap)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso, terraincolor, false, use_coloredspecmap);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso, terraincolor, false, use_coloredspecmap);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, false, use_coloredspecmap);} }  \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

							
#define DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
				
#define DEFINE_STANDART_TECHNIQUE_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor, flagwave_type, use_envmap, use_coloredspecmap)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, terraincolor, use_envmap, use_coloredspecmap);} } //STR_TODO lighting?
							
							
#define DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } 
							
#else 

#define DEFINE_STANDART_TECHNIQUE(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_coloredspecmap)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso,true,false, use_coloredspecmap);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, false, use_aniso,true,false, use_coloredspecmap);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, false); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso,true,false, use_coloredspecmap);} }  \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)

							

#define DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				DEFINE_LIGHTING_TECHNIQUE(tech_name, 0, use_bumpmap, use_skinning, use_specularfactor, use_specularmap)
				
#define DEFINE_STANDART_TECHNIQUE_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, false, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap);} } //STR_TODO lighting?
							
							
#define DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)	\
				technique tech_name	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_NONE, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDW	\
				{ pass P0 { VertexShader = compile VS_PROFILE vs_main_standart_Instanced(PCF_DEFAULT, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } \
				technique tech_name##_SHDWNVIDIA	\
				{ pass P0 { VertexShader = compile VS_PROFILE_EXT vs_main_standart_Instanced(PCF_NVIDIA, use_bumpmap, use_skinning, flagwave_type, use_envmap); \
							PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, use_bumpmap, use_specularfactor, use_specularmap, true, use_aniso, true, use_envmap, use_coloredspecmap, parallaxmapping_type);} } 

#endif //USE_PRECOMPILED_SHADER_LISTS


DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospecmap, 				true, false, true, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_specmap, 				true, false, true, true,  false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_specmap_colorspec, 				true, false, true, true,  false, true, 0, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_nospecmap, 				true, true,  true, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_specmap, 					true, true,  true, true,  false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_specmap_colorspec, 					true, true,  true, true,  false, true, 0, true)
                 
// DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)	\                 
//high versions: 
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_nospecmap_high, 		true, true,  true, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_specmap_high, 		true, true,  true, true , false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_specmap_colorspec_high, 		true, true,  true, true , false, true, 0, false, true, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospecmap_high, 	true, false,  true, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_specmap_high, 		true, false,  true, true , false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_specmap_colorspec_high, 		true, false,  true, true , false, true, 0, false, true, false)

// High quality Envmap shaders
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse, 	        	 false, false,  true, true , false, true, 0, true, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse_colorspec, 	        	 false, false,  true, true , false, true, 0, true, true, false)
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse_skin_bump, 	 true, true,  true, true , false, true, 0, true, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse_skin_bump_colorspec, 	 true, true,  true, true , false, true, 0, true, true, false)
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse_noskin_bump, true, false,  true, true , false, true, 0, true, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( envmap_specular_diffuse_noskin_bump_colorspec, true, false,  true, true , false, true, 0, true, true, false)

//-----------------------------------------------
//nobump versions:
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospecmap, 			false, false, true, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospecmap_noterraincolor, false, false, true, false, false, false, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_specmap, 				false, false, true, true , false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_specmap_colorspec, 				false, false, true, true , false, true, 0, true)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_nospecmap, 				false,  true, true, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_specmap, 				false,  true, true, true , false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_specmap_colorspec, 				false,  true, true, true , false, true, 0, true)
                                                                                        
//-----------------------------------------------
//nospec versions:
//
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospec, 				false, false, false, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_nobump_nospec_noterraincolor, 				false, false, false, false, false, false, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospec, 				true,  false, false, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_noskin_bump_nospec_noterraincolor, 	true,  false, false, false, false, false, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_nospec, 				false,  true, false, false, false, true, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_nobump_nospec_noterraincolor, 				false,  true, false, false, false, false, 0, false)
DEFINE_STANDART_TECHNIQUE( standart_skin_bump_nospec, 					true,   true, false, false, false, true, 0, false)

DEFINE_STANDART_TECHNIQUE( pennon_shader_nobump, 				false, false, false, false, false, false, 1, false)
DEFINE_STANDART_TECHNIQUE( flag_shader_nobump, 				false, false, false, false, false, false, 2, false)
DEFINE_STANDART_TECHNIQUE( sail_shader_nobump, 				false, false, false, false, false, false, 3, false)
DEFINE_STANDART_TECHNIQUE( ctf_pennon_shader_nobump, 				false, false, false, false, false, false, 4, false)
DEFINE_STANDART_TECHNIQUE( pennon_vertical_shader_nobump, 				false, false, false, false, false, false, 1, false)

//nospec_high
// DEFINE_STANDART_TECHNIQUE_HIGH(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospec_high, 				true, false, false, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bumpparallaxfloor_nospec_high, 				true, false, false, false, false, true, 0, false, false, 1)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bumpparallax_nospec_high, 				true, false, false, false, false, true, 0, false, false, 2)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_nobump_nospec_high ,false, false, false, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bump_nospec_high_noterraincolor,true, false, false, false, false, false, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bumpparallaxfloor_nospec_high_noterraincolor,true, false, false, false, false, false, 0, false, false, 1)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_bumpparallax_nospec_high_noterraincolor,true, false, false, false, false, false, 0, false, false, 2)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_noskin_nobump_nospec_high_noterraincolor,false, false, false, false, false, false, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_bump_nospec_high, 				true,  true, false, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_nobump_nospec_high, 				false,  true, false, false, false, true, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( standart_skin_nobump_nospec_high_noterraincolor, 				false,  true, false, false, false, false, 0, false, false, false)

// Flags have no terrain color!
DEFINE_STANDART_TECHNIQUE_HIGH( pennon_shader      ,true, false, false, false, false, false, 1, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( flag_shader        ,true, false, false, false, false, false, 2, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( sail_shader        ,true, false, false, false, false, false, 3, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( ctf_pennon_shader  ,true, false, false, false, false, false, 4, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH( pennon_vertical_shader      ,true, false, false, false, false, false, 5, false, false, false)


///--------
// DEFINE_STANDART_TECHNIQUE_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, terraincolor, flagwave_type, use_envmap, use_coloredspecmap)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospecmap_Instanced, 				        	true, false, true, false, false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_specmap_Instanced, 				        	false, false, true, true , false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_specmap_Instanced_colorspec, 				false, false, true, true , false, true, 0, false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_specmap_Instanced, 					          true, false, true, true,  false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_specmap_Instanced_colorspec, 					true, false, true, true,  false, true, 0, false, true)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_nospecmap_Instanced, 				        false, false, false, false, false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_nospecmap_noterraincolor_Instanced, false, false, false, false, false, false, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospec_high_Instanced, 			        	true, false, false, false, false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_bump_nospec_high_noterraincolor_Instanced, true, false, false, false, false, false, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_nospec_high_Instanced,              false, false, false, false, false, true, 0, false, false)
DEFINE_STANDART_TECHNIQUE_INSTANCED( standart_noskin_nobump_nospec_high_noterraincolor_Instanced, false, false, false, false, false, false, 0, false, false)

// DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED(tech_name, use_bumpmap, use_skinning, use_specularfactor, use_specularmap, use_aniso, flagwave_type, use_envmap, use_coloredspecmap, parallaxmapping_type)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bump_specmap_high_Instanced, 		true, false,  true, true , false, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bump_specmap_high_Instanced_colorspec, 		true, false,  true, true , false, 0, false, true, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bump_nospecmap_high_Instanced, 	true, false,  false, false, false, 0, false, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bumpparallaxfloor_nospecmap_high_Instanced, 	true, false,  false, false, false, 0, false, false, 1)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( standart_noskin_bumpparallax_nospecmap_high_Instanced, 	true, false,  false, false, false, 0, false, false, 2)

DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( envmap_specular_diffuse_Instanced, 	    	      false, false, true, true , false, 0, true, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( envmap_specular_diffuse_Instanced_colorspec, 	    	      false, false, true, true , false, 0, true, true, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( envmap_specular_diffuse_Instanced_bump, 	    	true,  false, true, true , false, 0, true, false, false)
DEFINE_STANDART_TECHNIQUE_HIGH_INSTANCED( envmap_specular_diffuse_Instanced_bump_colorspec, 	    	true,  false, true, true , false, 0, true, true, false)

//aniso versions:       
// technique nospecular_skin_bumpmap_high_aniso
technique standart_skin_bump_nospecmap_high_aniso
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, true, true, false,false);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_NONE, false, true);
	}
}
technique standart_skin_bump_nospecmap_high_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, true, true, false,false);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_DEFAULT, false, true);
	}
}
technique standart_skin_bump_nospecmap_high_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, true, true, false,false);
		//PixelShader = compile PS_PROFILE_EXT ps_main_standart(PCF_NVIDIA, true, true, false, true, true);
		PixelShader = compile PS_PROFILE_EXT ps_main_standart_old_good(PCF_NVIDIA, false, true);
	}
}

// technique specular_skin_bumpmap_high_aniso
technique standart_skin_bump_specmap_high_aniso
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_NONE, true, true, false,false);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_NONE, true, true, true, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_NONE, true, true);
	}
}
technique standart_skin_bump_specmap_high_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_standart(PCF_DEFAULT, true, true, false,false);
		//PixelShader = compile PS_PROFILE_HIGH ps_main_standart(PCF_DEFAULT, true, true, true, true, true);
		PixelShader = compile PS_PROFILE_HIGH ps_main_standart_old_good(PCF_DEFAULT, true, true);
	}
}
technique standart_skin_bump_specmap_high_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_main_standart(PCF_NVIDIA, true, true, false,false);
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
	half4 Color				: COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
  
	float  Fog				    : FOG;
};

VS_OUTPUT_SIMPLE_HAIR vs_hair (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SIMPLE_HAIR, Out);
	
	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, true);
	#endif */
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = vColor * diffuse_light;

	//shadow mapping variables
	half wNdotSun = dot(vWorldN, -vSunDir);
	Out.SunLight =  max(0.2f * (wNdotSun + 0.9f),wNdotSun) * vSunColor * vColor;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_hair(VS_OUTPUT_SIMPLE_HAIR In, uniform const int PcfMode, uniform const bool no_blend = false)
{
	PS_OUTPUT Output;
	
	half4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
  half4 tex2_col;
  if (!no_blend)
  {
	  tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
  }
	
	half4 final_col;
	
	INPUT_TEX_GAMMA(tex1_col.rgb);
	
	final_col = tex1_col * vMaterialColor;
	if (!no_blend)
  {
    half alpha = saturate(((2.0h * vMaterialColor2.a ) + tex2_col.a) - 1.9h);
    final_col.rgb *= (1.0h - alpha);
    final_col.rgb += tex2_col.rgb * alpha;
	}
  
	//    tex_col = tex2_col * vMaterialColor2.a + tex1_col * (1.0f - vMaterialColor2.a);
	
	
	half4 total_light = In.Color;
	if ((PcfMode != PCF_NONE))
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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

technique hair_shader_noblend
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair(PCF_NONE);
		PixelShader = compile PS_PROFILE_HIGH ps_hair(PCF_NONE, true);
	}
}
technique hair_shader_noblend_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair(PCF_DEFAULT);
		PixelShader = compile PS_PROFILE_HIGH ps_hair(PCF_DEFAULT, true);
	}
}
technique hair_shader_noblend_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_hair(PCF_NVIDIA);
		PixelShader = compile PS_PROFILE_EXT ps_hair(PCF_NVIDIA, true);
	}
}
              
              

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
  
  half4 VertexColor			: COLOR0;
	
  float2 Tex0					: TEXCOORD0;
	half4 VertexLighting		: TEXCOORD1;
  half3 normal				: TEXCOORD2;
	half3 tangent				: TEXCOORD3;
	half3 viewVec				: TEXCOORD4;
	half3 ShadowTexCoord		: TEXCOORD5;
	half2 ShadowTexelPos		: TEXCOORD6;
  
	float  Fog				    : FOG;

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
	half3 vWorldN = normalize(mul((float3x3)matWorld, In.vNormal)); //normal in world space

	//float3 P = mul(matWorldView, In.vPosition).xyz; //position in view space

	Out.Tex0 = In.tc;

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, true);
	#endif */
	
	//apply material color
	Out.VertexLighting = saturate(In.vColor * diffuse_light);
	
	Out.VertexColor = In.vColor;
	
	if(true) {
		half3 Pview = (vCameraPos.xyz - vWorldPos.xyz);
		Out.normal = vWorldN;//normalize( mul( matWorld, In.vNormal ) );
		Out.tangent = normalize( mul((float3x3)matWorld, In.vTangent ) );
		Out.viewVec = normalize( Pview );
	}
	
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
//	float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}
PS_OUTPUT ps_hair_aniso(VS_OUTPUT_HAIR In, uniform const int PcfMode, uniform const bool no_blend = false)
{
	PS_OUTPUT Output;

	//vMaterialColor2.a -> age slider 0..1
	//vMaterialColor -> hair color
	
	half3 lightDir = -vSunDir;
	half3 hairBaseColor = vMaterialColor.rgb;


	// diffuse term
	half3 diffuse = hairBaseColor * vSunColor.rgb * In.VertexColor.rgb * HairDiffuseTerm(In.normal, lightDir);
			

	half4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex1_col.rgb);
  
  half4 tex2_col;
  half alpha;
  if (!no_blend)
  {
    tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
    alpha = saturate(((2.0h * vMaterialColor2.a ) + tex2_col.a) - 1.9h);
  }
	
	half4 final_col = tex1_col;
	final_col.rgb *= hairBaseColor;
  
  if (!no_blend)
  {
    final_col.rgb *= (1.0h - alpha);
    final_col.rgb += tex2_col.rgb * alpha;
	}
  
	half sun_amount = 1.0h;
	if ((PcfMode != PCF_NONE))
	{
		 sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	
	half3 specular = calculate_hair_specular(In.normal, In.tangent, lightDir, In.viewVec, In.Tex0);
	
	half3 total_light = vAmbientColor.rgb;
	total_light.rgb += (((diffuse + specular) * sun_amount));
	
	//float4 total_light = vAmbientColor;
	//total_light.rgb += diffuse+ * sun_amount;
	total_light.rgb += In.VertexLighting.rgb;
	
	Output.RGBColor.rgb = total_light.rgb * final_col.rgb;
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
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_NONE, false);
	}
}
technique hair_shader_aniso_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso(PCF_DEFAULT);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_DEFAULT, false);
	}
}
technique hair_shader_aniso_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_hair_aniso(PCF_NVIDIA);
		PixelShader = compile PS_PROFILE_EXT ps_hair_aniso(PCF_NVIDIA, false);
	}
}

technique hair_shader_aniso_noblend
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso(PCF_NONE);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_NONE, true);
	}
}
technique hair_shader_aniso_noblend_SHDW
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_hair_aniso(PCF_DEFAULT);
		PixelShader = compile PS_PROFILE_HIGH ps_hair_aniso(PCF_DEFAULT, true);
	}
}
technique hair_shader_aniso_noblend_SHDWNVIDIA
{
	pass P0
	{
		VertexShader = compile VS_PROFILE_EXT vs_hair_aniso(PCF_NVIDIA);
		PixelShader = compile PS_PROFILE_EXT ps_hair_aniso(PCF_NVIDIA, true);
	}
}

#endif

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
#ifdef FACE_SHADERS

struct VS_OUTPUT_SIMPLE_FACE
{
	float4 Pos					: POSITION;
  
	half4 Color					: COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
  
	float  Fog				    : FOG;
};
VS_OUTPUT_SIMPLE_FACE vs_face (uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_SIMPLE_FACE, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;
	//   diffuse_light.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, true);
	#endif
	 */
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
  
  half4 vMaterialColorCombination = vMaterialColor * vColor;
  
	Out.Color = vMaterialColorCombination * diffuse_light;

	//shadow mapping variables
	half wNdotSun = dot(vWorldN, -vSunDir);
	Out.SunLight =  max(0.2h * (wNdotSun + 0.9h),wNdotSun) * vSunColor * vMaterialColorCombination;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_face(VS_OUTPUT_SIMPLE_FACE In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	half4 tex1_col = tex2D(MeshTextureSampler, In.Tex0);
	half4 tex2_col = tex2D(Diffuse2Sampler, In.Tex0);
	
	half4 tex_col;
	
	tex_col = tex2_col * In.Color.a + tex1_col * (1.0h - In.Color.a);
	
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	if ((PcfMode != PCF_NONE))
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
	
	half4 VertexColor			: COLOR0;
	
  float2 Tex0					: TEXCOORD0;
	float3 WorldPos             : TEXCOORD1;
	half3 ViewVec              : TEXCOORD2;
	half3 SunLightDir			: TEXCOORD3;
	//half4 PointLightDir		: TEXCOORD4;
	half4 ShadowTexCoord		: TEXCOORD4;
	half2 ShadowTexelPos		: TEXCOORD5;
#ifdef  INCLUDE_VERTEX_LIGHTING
	half3 VertexLighting		: TEXCOORD6;
#endif
  float  Fog				    : FOG;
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
	// The bind pose position for the blood decals. BindPos is in this struct already for
	// the rest of the family and this shader simply never wrote it. Native's packing is
	// not available here: the three spare w it uses are the sky cube's world normal.
	Out.BindPos = vPosition.xyz;
#endif

	
	float4 vObjectPos;
	half3 vObjectN, vObjectT, vObjectB;
	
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

			// If the object is upside down, reverse the binormal or you will see edges in the rigged model.
			float3 crossy = cross(vNormal,vTangent);
			float dotty = dot(crossy,vBinormal);
			if(dotty < 0.0f) {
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

	
	half3 vWorldN = normalize(mul((float3x3)matWorld, vObjectN));
	
	half3x3 TBNMatrix;
	if(use_bumpmap) {
		half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vObjectB));
		half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vObjectT));
		TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	}
	

	if(use_bumpmap) {
		Out.SunLightDir.xyz = normalize(mul(TBNMatrix, -vSunDir));
		Out.SkyLightDir.xyz = mul(TBNMatrix, -vSkyLightDir);
#if defined (SHADER_MODEL_3)
		// The world normal, split across the three spare components.
		Out.SunLightDir.w = vWorldN.x;
		Out.SkyLightDir.w = vWorldN.y;
		Out.ViewDir.w = vWorldN.z;
#endif
	} else {
		Out.SunLightDir.xyz = vWorldN;
	}
	Out.VertexColor = vVertexColor;
	
	
	//point lights, nope one is enough for faces.
/* 	#ifdef INCLUDE_VERTEX_LIGHTING
	Out.VertexLighting = calculate_point_lights_diffuse_ex_1(vWorldPos.xyz, vWorldN, true).rgb;
	#endif */
	
/* 	
	#ifndef USE_LIGHTING_PASS 
	const int effective_light_index = iLightIndices[0];
	half3 point_to_light = vLightPosDir[effective_light_index]-vWorldPos.xyz;
	half LD = dot(point_to_light, point_to_light);
	Out.PointLightDir.a = saturate(1.0h/LD);	//prevent bloom for 1 meters
	
	if(use_bumpmap) {
		Out.PointLightDir.xyz = mul(TBNMatrix, normalize(point_to_light));
	} else {
		Out.PointLightDir.xyz = normalize(point_to_light);
	}
	#endif */
	
	
	if(use_bumpmap) {
		Out.ViewDir.xyz =  mul(TBNMatrix, normalize(vCameraPos.xyz - vWorldPos.xyz));
	}
	else {
		Out.ViewDir.xyz =  normalize(vCameraPos.xyz - vWorldPos.xyz);
	}
	
  if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
//		Out.ShadowTexCoord.w = 1.0h;
    if (PcfMode != PCF_NVIDIA)
    {
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
    }
	}
  
	//float3 P = mul(matWorldView, vObjectPos).xyz; //position in view space
	
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
#ifdef INCLUDE_VERTEX_LIGHTING
	CLAMP_COLOR_OUTPUT(Out.VertexLighting);
#endif
#if defined (SHADER_MODEL_3)
	Out.WorldPos = vWorldPos.xyz;
#endif

	return Out;
}

PS_OUTPUT ps_main_standart_face_mod( VS_OUTPUT_STANDART In, uniform const int PcfMode, 
										uniform const bool use_bumpmap, uniform const bool use_ps2a )
{ 
	PS_OUTPUT Output;

	half3 total_light = vAmbientColor.rgb;//In.LightAmbient;

	half3 normal;
	
	if(use_bumpmap)
	{
		half3 tex1_norm, tex2_norm;
		tex1_norm = tex2D(NormalTextureSampler, In.Tex0.xy).rgb;
		
		if(use_ps2a) {//add old's normal map with ps2a 
			tex2_norm = tex2D(SpecularTextureSampler, In.Tex0.xy).rgb;
			normal = lerp(tex1_norm, tex2_norm, In.VertexColor.a);	// blend normals different?
			normal = 2.0h * normal - 1.0h;		
			normal = normalize(normal);
		}
		else {
			normal = (2.0h * tex1_norm - 1.0h);
		}
	}
	else {
		normal = In.SunLightDir.xyz;
	}
	
	half sun_amount = 1.0;
	if (PcfMode != PCF_NONE)
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	
	if(use_bumpmap)
	{
		total_light += face_NdotL(In.SunLightDir.xyz, normal.xyz) * sun_amount * vSunColor.rgb;
		if(use_ps2a) {
			total_light += face_NdotL(In.SkyLightDir.xyz, normal.xyz) * vSkyLightColor.rgb;
		}
	}
	else 
	{
		total_light += face_NdotL(-vSunDir, normal.xyz) * sun_amount * vSunColor.rgb;
		if(use_ps2a) {
			total_light += face_NdotL(-vSkyLightDir, normal.xyz) * vSkyLightColor.rgb;
		}
	}

	/*half3 point_lighting = 0;
 	#ifndef USE_LIGHTING_PASS 
		half light_atten = In.PointLightDir.a * 0.9h;
		const int effective_light_index = iLightIndices[0];
		point_lighting += light_atten * face_NdotL(In.PointLightDir.xyz, normal.xyz) * vLightDiffuse[effective_light_index].rgb;
	#endif 
	
	#ifdef INCLUDE_VERTEX_LIGHTING
		if(use_ps2a) { point_lighting += In.VertexLighting; }
	#endif
	total_light.rgb += point_lighting;*/

	if (PcfMode != PCF_NONE)
		Output.RGBColor.rgb = total_light.rgb;
	else
		Output.RGBColor.rgb = min(total_light.rgb, 2.0f);
		
	// Output.RGBColor.rgb = total_light.rgb;
	
	half3 tex1_col = tex2D(MeshTextureSampler, In.Tex0.xy).rgb;
	half3 tex2_col = tex2D(Diffuse2Sampler, In.Tex0.xy).rgb;
	half3 tex_col = lerp(tex1_col, tex2_col, In.VertexColor.a);
	
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	Output.RGBColor.rgb *= tex_col;
	Output.RGBColor.rgb *= (In.VertexColor.rgb * vMaterialColor.rgb);
	
	if(use_ps2a) {
		half3 fSpecular = 0;
		
		half3 specColor =  vSpecularColor.rgb * vSunColor.rgb;	//float4(1.0, 0.9, 0.8, 1.0) * 2;//
		if(false) {	//we dont have specularmap yet-> used for normalmap2
			specColor *= tex2D(SpecularTextureSampler, In.Tex0.xy).rgb;
		}
		
		half3 vHalf = normalize( In.ViewDir.xyz + In.SunLightDir.xyz );
		fSpecular = specColor * pow( saturate(dot(vHalf, normal)), fMaterialPower) * sun_amount; 
		
		half fresnel = saturate(1.0h - dot(In.ViewDir.xyz, normal));
		Output.RGBColor.rgb += fSpecular * fresnel;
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
		float3 bindPos = In.BindPos;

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
	
	half3 vObjectN = normalize(  mul((float3x3)matWorldArray[vBlendIndices.x], vNormal) * vBlendWeights.x
								+ mul((float3x3)matWorldArray[vBlendIndices.y], vNormal) * vBlendWeights.y
								+ mul((float3x3)matWorldArray[vBlendIndices.z], vNormal) * vBlendWeights.z
								+ mul((float3x3)matWorldArray[vBlendIndices.w], vNormal) * vBlendWeights.w);

	float4 vWorldPos = mul(matWorld,vObjectPos);
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	half3 vWorldN = normalize(mul((half3x3)matWorld, vObjectN)); //normal in world space

	//float3 P = mul(matView, vWorldPos).xyz; //position in view space

	Out.Tex0 = tc;

	//light computation
	Out.Color = vAmbientColor;
	//   Out.Color.rgb *= gradient_factor * (gradient_offset + vWorldN.z);

	//directional lights, compute diffuse color
	Out.Color += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	Out.Color += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif */

	//apply material color
  
  half4 stuffcolors = vMaterialColor * vColor;
  
	Out.Color *= stuffcolors;
	Out.Color = min(1, Out.Color);

	//shadow mapping variables
	half wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = wNdotSun * vSunColor * stuffcolors;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
//		Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}

	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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

// Beaver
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
	
	half4 Color				: COLOR0;
  
	float2 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
  
  float  Fog				    : FOG;
};

struct VS_OUTPUT_FLORA_NO_SHADOW
{
	float4 Pos					: POSITION;
  
	half4 Color					: COLOR0;
	
  float2 Tex0					: TEXCOORD0;
  
	float  Fog				    : FOG;
};


// AON wind animation for flora.
float3 CalcFloraVertexAnimation(float2 Offset)
{
  const float displacementamp = 0.033f * -40.0f; //applying user-specified amplitude
  const float displacementfreq = 0.33f * 3.6f; //applying user-specified frequency
  const float displacementscale = 2.5f * (vFloraWindStrength * 0.129f); //applying user-specified scale 0.014 + 4 = 0.018
  
  const float grandwave = sin(time_var * 0.2f);
  
 // const float standardoffsetx = (vFloraWindStrength * 0.75f); // 0.1
 // const float standardoffsety = (standardoffsetx * 0.5f); 
  
  float3 wind = 0;

  // create wind X/Y displacement coefficients using world-space vertex positions
  wind.x += sin (Offset.x * displacementamp + time_var * displacementfreq) * displacementscale;
  wind.y += cos (Offset.y * (displacementamp * 0.5f) + time_var * displacementfreq) * (displacementscale * 0.5f);
  
  wind *= grandwave;
  
  wind.x -= displacementscale;
  wind.z += (wind.x * 0.5f);// * 0.8);
  wind.y -= (displacementscale * 0.5f);
  
  return wind;
}

float3 CalcFloraPineVertexAnimation(float3 Offset)
{  
  const float displacementamp = 0.033f * -40.0f; //applying user-specified amplitude
  const float displacementfreq = 0.33f * 3.6f; //applying user-specified frequency
  const float displacementscale = 2.5f * (vFloraWindStrength * 0.129f); //applying user-specified scale 0.014 + 4 = 0.018
  
  const float grandwave = sin(time_var * 0.2f);
  
 // const float standardoffsetx = (vFloraWindStrength * 0.75f); // 0.1
 // const float standardoffsety = (standardoffsetx * 0.5f); 
  
  float3 wind = 0;

  // create wind X/Y displacement coefficients using world-space vertex positions
  wind.x += sin ((Offset.z-(Offset.x * 2.0f)) * displacementamp + time_var * displacementfreq) * displacementscale;
  wind.y += cos (Offset.y * (displacementamp * 0.5f) + time_var * displacementfreq) * (displacementscale * 0.5f);
  
  wind *= grandwave;
  
  wind.x -= displacementscale;
  wind.z += (wind.x * 0.5f);// * 0.8);
  wind.y -= (displacementscale * 0.5f);
  
 // Offset.xyz += wind;
  return wind;//Offset.xyz;
}

VS_OUTPUT_FLORA vs_plume(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_plume_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
/*   float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_plume_skinned(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
 
  float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
 
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	float4 vWorldPos = (float4)mul(matWorld,vObjectPos);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_plume_skinned_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
  
	Out.Pos = mul(matWorldViewProj, vObjectPos);

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
  float3 vWorldPos = mul(matWorld,vObjectPos).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_plume_move(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.x >= 0.18 && tc.x <= 0.25)
    && (tc.y >= 0.18 && tc.y <= 0.25)
     )
     {}
     else
     {
 // vPosition.y += sin(time_var * 0.5);//((sin((time_var * 0.7)+((vPosition.z+(vPosition.y-vPosition.x)) * 0.001)))*0.02);
  vPosition.x += (sin((time_var * 2.3)+vPosition.x+(vPosition.y-vPosition.x)) * 0.015) * noise(time_var);
  vPosition.y += (sin((time_var * 2.3)+vPosition.y+(vPosition.y-vPosition.x)) * 0.015) * noise(time_var);
  vPosition.z += (cos((time_var * 2.3)+vPosition.z+(vPosition.y-vPosition.x)) * 0.015) * noise(time_var);
  //((sin((time_var * 2.2)+((vPosition.z+(vPosition.y-vPosition.x)) * 0.5)))*0.14);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);


	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_plume_move_no_shadow(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

  vPosition.z += ((sin((time_var * 2.2)+((vPosition.z+(vPosition.y-vPosition.x)) * 0.1)))*0.14);
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,vPosition);

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc;
	Out.Color = vColor * vMaterialColor;

	//apply fog
//	float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_flowermove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.x <= 0.41)
    || (tc.y >= 0.55)
    || (tc.x >= 0.65)
    || (tc.x <= 0.5 && tc.y <= 0.2)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_flowermove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.x <= 0.41)
    || (tc.y >= 0.55)
    || (tc.x >= 0.65)
    || (tc.x <= 0.5 && tc.y <= 0.2)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_sprucemove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y >= 0.60 )
    || (tc.y >= 0.1 && tc.y <= 0.45)
    || (tc.y >= 0.45 && tc.x <= 0.85)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraPineVertexAnimation(vPosition.xyz);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_sprucemove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.y >= 0.60 )
    || (tc.y >= 0.1 && tc.y <= 0.45)
    || (tc.y >= 0.45 && tc.x <= 0.85)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraPineVertexAnimation(vPosition.xyz);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_oimleavesmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y <= 0.1)
    || (tc.x >= 0.65)
    || (tc.y >= 0.3 && tc.y <= 0.5)
    || (tc.y >= 0.65 && tc.y <= 0.8)
    || ((tc.y >= 0.5 && tc.y <= 0.65) && ((tc.x >= 0.1 && tc.x <= 0.25) || (tc.x >= 0.5)))
    || ((tc.y >= 0.8) && (tc.x >= 0.15 && tc.x <= 0.43))
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraPineVertexAnimation(vPosition.xyz);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_oimleavesmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.y <= 0.1)
    || (tc.x >= 0.65)
    || (tc.y >= 0.3 && tc.y <= 0.5)
    || (tc.y >= 0.65 && tc.y <= 0.8)
    || ((tc.y >= 0.5 && tc.y <= 0.65) && ((tc.x >= 0.1 && tc.x <= 0.25) || (tc.x >= 0.5)))
    || ((tc.y >= 0.8) && (tc.x >= 0.15 && tc.x <= 0.43))
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraPineVertexAnimation(vPosition.xyz);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_topmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if(tc.y <= 0.25)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy);
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_topmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if(tc.y <= 0.25)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

//	float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_topleftmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y <= 0.25)
    || (tc.x <= 0.25)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition); //vPosition

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_topleftmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

  if ( (tc.y <= 0.25)
    || (tc.x <= 0.25)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_toprightmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);

  if ( (tc.y <= 0.25)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_toprightmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.y <= 0.25)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
//	float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_topleftrightmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y <= 0.25)
    || (tc.x <= 0.25)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_topleftrightmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.y <= 0.25)
    || (tc.x <= 0.25)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

//	float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
//	float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_bottommove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if (tc.y >= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_bottommove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

  if (tc.y >= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_bottomrightmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y >= 0.75)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_bottomrightmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);

  if ( (tc.y >= 0.75)
    || (tc.x >= 0.75)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

//	float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_bottomleftmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y >= 0.75)
    || (tc.x <= 0.25)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_bottomleftmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if ( (tc.y >= 0.75)
    || (tc.x <= 0.25)
     )
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_leftmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if (tc.x <= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_leftmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if (tc.x <= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA vs_flora_rightmove(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if (tc.x >= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

VS_OUTPUT_FLORA_NO_SHADOW vs_flora_no_shadow_rightmove(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA_NO_SHADOW, Out);
  
  if (tc.x >= 0.75)
  {
    // AON wind animation for flora.
    vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

//	float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

// ------------------------- AON  end


VS_OUTPUT_FLORA vs_flora(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0
	// How far up its own plant this vertex sits, baked into the second vertex colour
	// by the engine for every module and whatever shaders it carries - the same weight
	// the module's own wind expression here does not use. Nothing in this file wrote
	// it and nothing here needs to; it has simply never been read.
	, float4 vWindWeight : COLOR1
	)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
	// AON wind animation for flora.
  vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	if (bFloraDirectionalLight)
	{
		// Up the plant, from the weight baked for the wind: nought at the base, one at the
		// crown. Centred on one so a forest keeps its average brightness.
		Out.SunLight.rgb *= lerp(1.0f - FLORA_CANOPY_CONTRAST, 1.0f + FLORA_CANOPY_CONTRAST, vWindWeight.a);
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;
	}
   
  
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matWorldView, orgPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

// used for LOD2/3
VS_OUTPUT_FLORA vs_flora_Instanced(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0,
								   //instance data:
								   float3   vInstanceData0 : TEXCOORD1,
								   float3   vInstanceData1 : TEXCOORD2,
								   float3   vInstanceData2 : TEXCOORD3,
								   float3   vInstanceData3 : TEXCOORD4)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
	
	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);

	//float4 orgPos = vPosition;	

  // AON wind animation for flora.
 // vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy);
 // 

	float4 vWorldPos = (float4)mul(matWorldOfInstance,vPosition); //vPosition
	Out.Pos = mul(matViewProj, vWorldPos);

	Out.Tex0 = tc;
  const half4 combicolor1 = (vAmbientColor + vSunColor * 0.06h);
	Out.Color = vColor * combicolor1; //add some sun color to simulate sun passing through leaves.
	Out.Color.a *= vMaterialColor.a;

	//shadow mapping variables
  const half4 combicolor2 = (vSunColor * 0.34h) * vMaterialColor;
	Out.SunLight = vColor * combicolor2;

	// No height weight here: the instanced path declares no COLOR1 at all, so this one
	// gets the light through the leaf and not the gradient down the plant.
	if (bFloraDirectionalLight)
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vMaterialColor.rgb * vColor.rgb;

	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	//shadow mapping variables end
	
	//apply fog
/* 	float3 P = mul(matView, vWorldPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora(VS_OUTPUT_FLORA In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	if (PcfMode != PCF_NONE)
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
    
  // AON wind animation for flora.
  vPosition.xyz += CalcFloraVertexAnimation(vPosition.xy); 
  
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;
  
	Out.Color = vColor * vMaterialColor;

	//apply fog
	//float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_flora_no_shadow(VS_OUTPUT_FLORA_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.x)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

VS_OUTPUT_FLORA vs_grass(uniform const int PcfMode, float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_FLORA, Out);
  
  if ( (tc.y <= 0.25)
    || (tc.y >= 0.5 && tc.y <= 0.75)
     ) 
  {
    // old anim
    // float transition = sin(time_var+vPosition.z+(vPosition.y-vPosition.x)) * 0.05;
    // vPosition.x += transition;
    // vPosition.y -= transition;
    
    const float displacementfreq = 0.33 * 3.6; //applying user-specified frequency
    const float displacementscale = 5.0 * (vFloraWindStrength * 0.093); //applying user-specified scale  //0.013
    const float displacementamp = 0.033 * -14; //applying user-specified amplitude
    const float grandwave = sin(time_var * 0.2);
    
    float3 wind = 0;

    // create wind X/Y displacement coefficients using world-space vertex positions
    wind.x += sin (vPosition.x * displacementamp + time_var * displacementfreq) * displacementscale;
    wind.y += cos (vPosition.y * (displacementamp * 0.5) + time_var * displacementfreq) * (displacementscale * 0.5);
    
    //vColor *= (wind.x * -0.5);
    
    wind.xy *= grandwave;
    
    wind.x += 0.20f;
    wind.z -= (wind.x);// * 0.8);
    wind.y += 0.10f;
    
    vPosition.xyz += wind; // add wind offset to vertex position
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	float4 vWorldPos = (float4)mul(matWorld,vPosition);

//	float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;

	Out.Color = vColor * vAmbientColor;

	//shadow mapping variables
	if (PcfMode != PCF_NONE)
	{
    const half4 precalcsun = (vSunColor * 0.55h) * vMaterialColor;
		Out.SunLight = vColor * precalcsun;
		
    half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	else
	{
    const half4 precalcsun2 =  vSunColor * 0.5h;
		Out.SunLight = vColor * precalcsun2;
	}
	// Added after both branches, and no gradient down the blade: grass is thirty
	// centimetres tall and has no crown to speak of. Backlit it does light up, and a
	// field against a low sun is where that reads most.
	if (bFloraDirectionalLight)
		Out.SunLight.rgb += flora_translucency(vWorldPos.xyz) * vColor.rgb;
	//shadow mapping variables end
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	Out.Color.a = min(1.0h,(1.0h - (d / grass_detail)) * 2.0h);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_grass(VS_OUTPUT_FLORA In, uniform const int PcfMode) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(GrassTextureSampler, In.Tex0);
	
	//    clip(tex_col.a - 0.05f);
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	if ((PcfMode != PCF_NONE))
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
  
	if ( (tc.y <= 0.25)
    || (tc.y >= 0.5 && tc.y <= 0.75)
     ) 
  {
    // old anim
    // float transition = sin(time_var+vPosition.z+(vPosition.y-vPosition.x)) * 0.05;
    // vPosition.x += transition;
    // vPosition.y -= transition;
    
    const float displacementfreq = 0.33 * 3.6; //applying user-specified frequency
    const float displacementscale = 5.0 * (vFloraWindStrength * 0.093); //applying user-specified scale  //0.013
    const float displacementamp = 0.033 * -14; //applying user-specified amplitude
    const float grandwave = sin(time_var * 0.2);
    
    float3 wind = 0;

    // create wind X/Y displacement coefficients using world-space vertex positions
    wind.x += sin (vPosition.x * displacementamp + time_var * displacementfreq) * displacementscale;
    wind.y += cos (vPosition.y * (displacementamp * 0.5) + time_var * displacementfreq) * (displacementscale * 0.5);
    
    //vColor *= (wind.x * -0.5);
    
    wind.xy *= grandwave;
    
    wind.x += 0.20f;
    wind.z -= (wind.x);// * 0.8);
    wind.y += 0.10f;
    
    vPosition.xyz += wind; // add wind offset to vertex position
  }
  
	Out.Pos = mul(matWorldViewProj, vPosition);
	//float4 vWorldPos = (float4)mul(matWorld,orgPos); //vPosition

	//float3 P = mul(matWorldView, orgPos).xyz; //position in view space

	Out.Tex0 = tc;
  
	Out.Color = vColor * vMaterialColor;

	//apply fog
//	float d = length(P);
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	Out.Color.a = min(1.0h,(1.0h - (d / grass_detail)) * 2.0h);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_grass_no_shadow(VS_OUTPUT_FLORA_NO_SHADOW In) 
{ 
	PS_OUTPUT Output;
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	
	FOLIAGE_CUTOUT(tex_col, vWse2FoliageClip.y)
	
	INPUT_TEX_GAMMA(tex_col.rgb);

	Output.RGBColor = tex_col * In.Color;
	OUTPUT_GAMMA(Output.RGBColor.rgb);
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	FOLIAGE_COVERAGE_OUT(Output.RGBColor.a);

	return Output;
}

// --  AON PLUME
DEFINE_TECHNIQUES(plume, vs_plume, ps_flora)

technique plume_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_plume_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}

DEFINE_LIGHTING_TECHNIQUE(plume_skinned, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(plume_skinned, vs_plume_skinned, ps_flora)

technique plume_skinned_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_plume_skinned_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}

DEFINE_LIGHTING_TECHNIQUE(plume_skinned, 0, 0, 0, 0, 0)


DEFINE_TECHNIQUES(plume_move, vs_plume_move, ps_flora)

technique plume_move_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_plume_move_no_shadow();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}

DEFINE_LIGHTING_TECHNIQUE(plume_move, 0, 0, 0, 0, 0)

// -- AON  FLORA specific side movement shaders

DEFINE_TECHNIQUES(flora_sprucemove, vs_flora_sprucemove, ps_flora)
technique flora_sprucemove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_sprucemove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_sprucemove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_flowermove, vs_flora_flowermove, ps_flora)
technique flora_flowermove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_flowermove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_flowermove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_oimleavesmove, vs_flora_oimleavesmove, ps_flora)
technique flora_oimleavesmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_oimleavesmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_oimleavesmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_topmove, vs_flora_topmove, ps_flora)
technique flora_topmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_topmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_topmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_topleftmove, vs_flora_topleftmove, ps_flora)
technique flora_topleftmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_topleftmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_topleftmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_toprightmove, vs_flora_toprightmove, ps_flora)
technique flora_toprightmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_toprightmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_toprightmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_topleftrightmove, vs_flora_topleftrightmove, ps_flora)
technique flora_topleftrightmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_topleftrightmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_topleftrightmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_bottommove, vs_flora_bottommove, ps_flora)
technique flora_bottommove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_bottommove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_bottommove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_bottomleftmove, vs_flora_bottomleftmove, ps_flora)
technique flora_bottomleftmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_bottomleftmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_bottomleftmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_bottomrightmove, vs_flora_bottomrightmove, ps_flora)
technique flora_bottomrightmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_bottomrightmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_bottomrightmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_rightmove, vs_flora_rightmove, ps_flora)
technique flora_rightmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_rightmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_rightmove, 0, 0, 0, 0, 0)

DEFINE_TECHNIQUES(flora_leftmove, vs_flora_leftmove, ps_flora)
technique flora_leftmove_PRESHADED
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_flora_no_shadow_leftmove();
		PixelShader = compile PS_PROFILE ps_flora_no_shadow();
	}
}
DEFINE_LIGHTING_TECHNIQUE(flora_leftmove, 0, 0, 0, 0, 0)

// -- AON  FLORA specific side movement shaders END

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
	half4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
	
	half3 ViewDir				: TEXCOORD4;
	half3 WorldNormal			: TEXCOORD5;
};
VS_OUTPUT_MAP vs_main_map(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, 
							float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space


	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;

	if (true /* _UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//apply material color
	//	Out.Color = min(1, vMaterialColor * vColor * diffuse_light);
	Out.Color = (vMaterialColor * vColor * diffuse_light);

	//shadow mapping variables
	half wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	// Both products, because vColor carries the baked shading into both of them in this
	// technique. Only rgb: the alpha of the vertex colour is how the map's layers blend
	// over one another, and the bake never touched it either.
	float map_relief = get_map_relief_shading(vWorldN);

	Out.Color.rgb *= map_relief;
	Out.SunLight.rgb *= map_relief;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos.xyz-vWorldPos.xyz);
	Out.WorldNormal = vWorldN;
	
	//apply fog
	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_map(VS_OUTPUT_MAP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	half sun_amount = 1;
	if ((PcfMode != PCF_NONE))
	{
		sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	Output.RGBColor =  tex_col * ((In.Color + In.SunLight * sun_amount));
	
	
	//add fresnel term
	{
		float fresnel = 1-(saturate(dot( normalize(In.ViewDir), normalize(In.WorldNormal))));
		fresnel *= fresnel;
		Output.RGBColor.rgb *= max(0.6f,fresnel+0.1f); 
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
	half4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	//float4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD1;
	half2 ShadowTexelPos		: TEXCOORD2;
	float  Fog				    : FOG;
	
	half3 SunLightDir			: TEXCOORD3;
	half3 SkyLightDir			: TEXCOORD4;
	
	half3 ViewDir				: TEXCOORD5;
	half3 WorldNormal			: TEXCOORD6;
};
VS_OUTPUT_MAP_BUMP vs_main_map_bump(uniform const int PcfMode, float4 vPosition : POSITION, 
									float3 vNormal : NORMAL, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
									float2 tc : TEXCOORD0, float4 vColor : COLOR0,float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 
	
	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;

	if (true /* _UseSecondLight*/)
	{
		diffuse_light += vLightColor;
	}

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;
	
	//point lights
/* 	#ifndef USE_LIGHTING_PASS
	diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	#endif */
	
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
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos.xyz-vWorldPos.xyz);
	Out.WorldNormal = vWorldN;
	
	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_main_map_bump(VS_OUTPUT_MAP_BUMP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	
	half3 normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0 * map_normal_detail_factor).rgb - 1.0h);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor * vMaterialColor * vColor;
	half4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor * vMaterialColor;// * vColor;  STR_TODO: vertex color needed??
	
	half sun_amount = 1;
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
	
	half4 Color				: COLOR0;
	float3 Tex0					: TEXCOORD0;
	half4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD2;
	half2 ShadowTexelPos		: TEXCOORD3;
	
	half3 ViewDir				: TEXCOORD6;
	half3 WorldNormal			: TEXCOORD7;
};

VS_OUTPUT_MAP_MOUNTAIN vs_map_mountain(uniform const int PcfMode, float4 vPosition : POSITION, float3 vNormal : NORMAL, 
										float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_MOUNTAIN, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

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
	half wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	
	Out.ViewDir = normalize(vCameraPos.xyz-vWorldPos.xyz);
	Out.WorldNormal = vWorldN;
	
	
	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_map_mountain(VS_OUTPUT_MAP_MOUNTAIN In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	tex_col.rgb += saturate(In.Tex0.z * (tex_col.a) - 1.5h);
	tex_col.a = 1.0h;
	
	if ((PcfMode != PCF_NONE))
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
		Output.RGBColor.rgb *= max(0.6f,fresnel+0.1f); 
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
	half4 Color					: COLOR0;
	float3 Tex0					: TEXCOORD0;
	//float4 SunLight				: TEXCOORD1;
	half3 ShadowTexCoord		: TEXCOORD1;
	half2 ShadowTexelPos		: TEXCOORD2;
	float  Fog				    : FOG;
	
	half3 SunLightDir			: TEXCOORD3;
	half3 SkyLightDir			: TEXCOORD4;
	
	half3 ViewDir				: TEXCOORD5;
	half3 WorldNormal			: TEXCOORD6;
};
VS_OUTPUT_MAP_MOUNTAIN_BUMP vs_map_mountain_bump(uniform const int PcfMode, float4 vPosition : POSITION, 
												float3 vNormal : NORMAL,  float3 vTangent : TANGENT, float3 vBinormal : BINORMAL,
												float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_MOUNTAIN_BUMP, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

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
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	Out.ViewDir = normalize(vCameraPos.xyz-vWorldPos.xyz);
	Out.WorldNormal = vWorldN;
	
	
	//apply fog
//	float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_map_mountain_bump(VS_OUTPUT_MAP_MOUNTAIN_BUMP In, uniform const int PcfMode)
{
	PS_OUTPUT Output;
	
	half4 sample_col = tex2D(MeshTextureSampler, In.Tex0.xy);
	
	INPUT_TEX_GAMMA(sample_col.rgb);
	half4 tex_col = sample_col;
	
	tex_col.rgb += saturate(In.Tex0.z * (sample_col.a) - 1.5h);
	tex_col.a = 1.0h;
	/*    
	float snow = In.Tex0.z * (0.1f + sample_col.a) - 1.5f;
	if (snow > 0.5f)
	{
		tex_col = float4(1.0f,1.0f,1.0f,1.0f);
	}
*/    

	
	half3 normal = (2.0h * tex2D(NormalTextureSampler, In.Tex0.xy * map_normal_detail_factor).rgb - 1.0h);
	
	//float wNdotSun = saturate(dot(vWorldN, -vSunDir));
	//Out.SunLight = (wNdotSun) * vSunColor;
	half4 In_SunLight = saturate(dot(normal, In.SunLightDir)) * vSunColor;
	

	if ((PcfMode != PCF_NONE))
	{
		half sun_amount = GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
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
	half4 Color	     : COLOR0;
	float2 Tex0          : TEXCOORD0;
	half3 LightDir		 : TEXCOORD1;//light direction for bump
	half3 CameraDir	 : TEXCOORD2;//camera direction for bump
	half4 PosWater		 : TEXCOORD3;//position according to the water camera
	float  Fog           : FOG;
};
VS_OUTPUT_MAP_WATER vs_map_water (uniform const bool reflections, float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float4 vColor : COLOR0, float4 vLightColor : COLOR1)
{
	INITIALIZE_OUTPUT(VS_OUTPUT_MAP_WATER, Out);

	Out.Pos = mul(matWorldViewProj, vPosition);

	float4 vWorldPos = (float4)mul(matWorld,vPosition);
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space

//	float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	Out.Tex0 = tc + texture_offset.xy;


	half4 diffuse_light = vAmbientColor + vLightColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	half wNdotSun = max(-0.0001h,dot(vWorldN, -vSunDir));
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
		half3 vWorldN = half3(0,0,1); //vNormal; //normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
		half3 vWorld_tangent  = half3(1,0,0); //normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
		half3 vWorld_binormal = half3(0,1,0); //normalize(cross(vWorld_tangent, vNormal)); //normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space

		half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

		half3 point_to_camera_normal = normalize(vCameraPos.xyz - vWorldPos.xyz);
		Out.CameraDir = mul(TBNMatrix, -point_to_camera_normal);
		Out.LightDir = mul(TBNMatrix, -vSunDir);
	}


	//apply fog
	//float d = length(P);
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}
PS_OUTPUT ps_map_water(uniform const bool reflections, VS_OUTPUT_MAP_WATER In) 
{ 
	PS_OUTPUT Output;
	Output.RGBColor =  In.Color;

	half4 tex_col = tex2D(MeshTextureSampler, In.Tex0);
	INPUT_TEX_GAMMA(tex_col.rgb);
	
	/////////////////////
	half3 normal;
	normal.xy = (2.0h * tex2D(NormalTextureSampler, In.Tex0 * 8).ag - 1.0h);
	normal.z = sqrt(1.0h - dot(normal.xy, normal.xy));
	
	half NdotL = saturate( dot(normal, In.LightDir) );
	half3 vView = normalize(In.CameraDir);

	// Fresnel term
	float fresnel = 1-(saturate(dot(vView, normal)));
	fresnel = 0.0204f + 0.9796 * (fresnel * fresnel * fresnel * fresnel * fresnel);
	Output.RGBColor.rgb += fresnel * In.Color.rgb;
	/////////////////////
		
	if(reflections)
	{
		//float4 tex = tex2D(ReflectionTextureSampler, g_HalfPixel_ViewportSizeInv.xy + 0.25f * normal.xy + float2(0.5f + 0.5f * (In.PosWater.x / In.PosWater.w), 0.5f - 0.5f * (In.PosWater.y / In.PosWater.w)));
		In.PosWater.xy += 0.35f * normal.xy;
		half4 tex = tex2Dproj(ReflectionTextureSampler, In.PosWater);
		INPUT_OUTPUT_GAMMA(tex.rgb);
		tex.rgb = min(tex.rgb, 4.0h);
		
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
	half4 Color				: COLOR0;
	float2 Tex0					: TEXCOORD0;
	float  Fog				    : FOG;
	
	float4 projCoord			: TEXCOORD1;
	float  Depth				: TEXCOORD2;
};

VS_DEPTHED_FLARE vs_main_depthed_flare(float4 vPosition : POSITION, float4 vColor : COLOR, float2 tc : TEXCOORD0)
{
	VS_DEPTHED_FLARE Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
  Out.Color = vColor * vMaterialColor;
	Out.Tex0 = tc;
	
	if(use_depth_effects) {
		Out.projCoord.xy = (float2(Out.Pos.x, -Out.Pos.y)+Out.Pos.w)/2;
		Out.projCoord.xy += (vDepthRT_HalfPixel_ViewportSizeInv.xy * Out.Pos.w);
		Out.projCoord.zw = Out.Pos.zw;
		Out.Depth = Out.Pos.z * far_clip_Inv;
	}

	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float3 vWorldPos = mul(matWorld,vPosition).xyz;
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.Color);
	return Out;
}

PS_OUTPUT ps_main_depthed_flare(VS_DEPTHED_FLARE In, uniform const bool sun_like, uniform const bool blend_adding) 
{ 
	PS_OUTPUT Output;
  
  half4 OutputColor = In.Color;
	OutputColor *= tex2D(MeshTextureSampler, In.Tex0);
  
  // clip == better alphatest performance
  clip(OutputColor.a - 0.01h);
  
	if(!blend_adding) {
		//this shader replaces "ps_main_no_shadow" which uses gamma correction..
		OUTPUT_GAMMA(OutputColor.rgb);
	}
	
	if(use_depth_effects) {	//add volume to in.depth?
		float depth = tex2Dproj(DepthTextureSampler, In.projCoord).r;
		
		float alpha_factor;
		
		if(sun_like) {
			// Retail reads the depth as an ATTENUATION and never as an occlusion test, so a
			// hill that blocks the sun outright still takes the glow in proportion to how far
			// away it stands - and the furthest ground of all, the ridge against the sky, takes
			// the most. The ceiling is what the twilight shafts already use for the same
			// question: a surface is entitled to the air in FRONT of it, not to a share of the
			// light it is hiding. The sky keeps the whole flare, because past the far clip
			// there is nothing in the way, and it keeps it as depth rather than as one so that
			// this line can only ever take light away, never add it.
			alpha_factor = (depth >= 0.999f) ? depth : min(depth, fWse2SunFlareAirlight);
      float densit = (fFogDensity+0.001f);
			float fog_factor = 1.001f - (10.f * densit);	//0.1 -> 0.0  & 0.01 -> 1.0
			alpha_factor *= fog_factor;
		}
		else {
			alpha_factor = saturate((depth-In.Depth) * 4096); 
		}
		
		if(blend_adding)  {
			OutputColor *= alpha_factor;	//pre-multiplied alpha
		}
		else  {
			OutputColor.a *= alpha_factor;
		}
	}
	
  Output.RGBColor = OutputColor;
  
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
#ifdef SPEEDTREE_SHADERS

 	//STR_TODO!
	#ifndef SPEEDTREE_NUM_WIND_MATRICES 
		#define SPEEDTREE_NUM_WIND_MATRICES 6
	#endif
	#ifndef SPEEDTREE_MAX_NUM_LEAF_ANGLES 
		#define SPEEDTREE_MAX_NUM_LEAF_ANGLES 8
	#endif
	#ifndef SPEEDTREE_NUM_360_IMAGES
		#define SPEEDTREE_NUM_360_IMAGES 64
	#endif

	#include "SpeedTrees5/Shaders/SpeedTree.fx"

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
		//STR_TODO: use derivative of get_wave_height! 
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

	Out.Tex0 = vWorldPos.xy; //tc + texture_offset.xy;	//STR_TODO

	Out.LightDir = 0;
	Out.LightDif = vAmbientColor;

	//directional lights, compute diffuse color
	Out.LightDir += mul(TBNMatrix, -vSunDir);
	Out.LightDif += vSunColor;
	Out.LightDir = normalize(Out.LightDir);

	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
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
	
	float3 cWaterColor = 2 * float3(20.0f/255.0f, 45.0f/255.0f, 100.0f/255.0f) * vSunColor.rgb;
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
#ifdef CLOTH_SHADERS

float4 cloth_size = float4(16.0f, 16.0f, 1.0f / 16.0f, 1.0f);
float4 cloth_winddir_effect = float4(0, 0, 1, 10.0f);
float4x4 cloth_world_mat;
float timestep = 0.01f;	//TODOC0: frame time independent

#define CLOTH_SPACE_SCALE (1.0f)
#define CLOTH_SPACE_SCALE_INV (1.0f / CLOTH_SPACE_SCALE)

bool is_static(float2 uv) {
	return uv.y < cloth_size.z;
	
	return (uv.y < cloth_size.z) && ( (uv.x > (1.0f-(cloth_size.z*5))) || (uv.x < (cloth_size.z*5)) || ((uv.x > 0.4) && (uv.x < 0.6)));

	//return uv.x < cloth_size.z;
	return (uv.y < cloth_size.z) && ( (uv.x > (1.0f-cloth_size.z)) || (uv.x < cloth_size.z));
}
bool is_seam(float2 uv) {
	return uv.x<(cloth_size.z) || uv.x>(1.0f-cloth_size.z) || uv.y<(cloth_size.z) || uv.y>(1.0f-cloth_size.z);
}
float4 default_cloth_pos(float2 uv) {
	static const float3 local_position = float3(-0.5f, 0.225f, -0.18f);
	float3 identity_size = float3((uv.x+local_position.x), (-uv.y+local_position.y), local_position.z);
	
	//cloth_size.x = size_x / cloth_size.z;
	float size_x = cloth_size.x * cloth_size.z * 0.5f;	//TODOC0: local size!?
	float size_y = cloth_size.y * cloth_size.z;
	float4 default_obj_space_pos = float4(size_x * identity_size.x, size_y * identity_size.y, identity_size.z, 1.0f);
	//float4 default_obj_space_pos = float4(identity_size.z, size_x * identity_size.x, size_y * identity_size.y, 1.0f);
	
	float uv_fac = identity_size.x;
	//float torsion1 = 0.0f;
	float torsion2 = 0.45f;
	default_obj_space_pos.z += (uv_fac*uv_fac)*torsion2;// + abs(uv_fac)*torsion1;
	
	return float4( mul(cloth_world_mat, default_obj_space_pos).xyz * CLOTH_SPACE_SCALE, 1.0f);
}
struct VS_OUTPUT_CLOTH1
{
	float4 Pos          : POSITION;
	float2 Tex0         : TEXCOORD0;
	float3 WorldNormal  : TEXCOORD1;
	
	float3 ShadowTexCoord		: TEXCOORD2;
	float2 ShadowTexelPos		: TEXCOORD3;
	float  Fog				    : FOG;
};
VS_OUTPUT_CLOTH1 vs_cloth_render1(uniform const int PcfMode, /*float3 vPositionReal : POSITION, */float2 tc : TEXCOORD0)
{
	VS_OUTPUT_CLOTH1 Out = (VS_OUTPUT_CLOTH1) 0;
	
    float4 coord = float4(tc, 0, 0);
	float4 vWorldPos = tex2Dlod(PositionSampler, coord);
	
	vWorldPos.xyz *= CLOTH_SPACE_SCALE_INV;
	
	half3 world_normal = tex2Dlod(NormalSampler, coord).rgb * 2.0f - 1.0f; 
	Out.WorldNormal = world_normal; 
	
	Out.Pos = mul(matViewProj, vWorldPos);
	Out.Tex0 = tc;
	
	
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
	}
	
	//apply fog
/* 	float3 P = mul(matView, vWorldPos).xyz; //position in view space
	float d = length(P); */
  float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(d, vWorldPos.z);
	
	return Out;
}
PS_OUTPUT ps_cloth_render1( uniform const int PcfMode, VS_OUTPUT_CLOTH1 In )
{ 
	PS_OUTPUT Output;
	
	if(is_static(In.Tex0))
	{
		Output.RGBColor = half4(1,0,0,1);
	}
	else
	{
		Output.RGBColor = 1.0h - tex2D(ClampedTextureSampler, In.Tex0);
	}
	
	half sun_amount = 1.0h;
	if (PcfMode != PCF_NONE)
	{
		sun_amount = 0.08h + GetSunAmount(PcfMode, In.ShadowTexCoord, In.ShadowTexelPos);
	}
	
	half3 world_normal = normalize(In.WorldNormal);
	float two_sided_light = sun_amount * max( saturate( dot(vSunDir, world_normal) ), saturate( dot(-vSunDir, world_normal) ) );
	half3 lighting = vSunColor * two_sided_light;
	Output.RGBColor.rgb *= lighting;
	Output.RGBColor *= vMaterialColor;
	
	half3 detail = 1.0h - tex2D(NormalTextureSampler, In.Tex0 * 10.0h);
	Output.RGBColor.rgb *= (0.5h + 0.5h*detail);
	
	APPLY_FOG(Output.RGBColor.rgb, In.Fog);
	return Output;
}

technique cloth_render1 {
	pass P0
	{
		VertexShader = compile vs_3_0 vs_cloth_render1(PCF_NONE);
		PixelShader = compile ps_3_0 ps_cloth_render1(PCF_NONE);
	}
}
technique cloth_render1_SHDW {
	pass P0
	{
		VertexShader = compile vs_3_0 vs_cloth_render1(PCF_DEFAULT);
		PixelShader = compile ps_3_0 ps_cloth_render1(PCF_DEFAULT);
	}
}
technique cloth_render1_SHDWNVIDIA {
	pass P0
	{
		VertexShader = compile vs_3_0 vs_cloth_render1(PCF_NVIDIA);
		PixelShader = compile ps_3_0 ps_cloth_render1(PCF_NVIDIA);
	}
}

////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
struct VS_OUTPUT_CLOTH_SIM
{
	float4 Pos          : POSITION;
	float2 Tex0         : TEXCOORD0;
};

VS_OUTPUT_CLOTH_SIM cloth_simulation_vs(float4 pos: POSITION, uniform const bool use_halfpixel_correction)
{
	VS_OUTPUT_CLOTH_SIM Out = (VS_OUTPUT_CLOTH_SIM) 0;
	
	Out.Pos = pos;
	Out.Tex0 = (float2(pos.x, -pos.y) * 0.5f + 0.5f);
	
	if(use_halfpixel_correction)
	{
		//Out.Tex0 *= (1.0f - cloth_size.z);	//resize it
		//Out.Tex0 += (cloth_size.z * 0.5f);	//move to center
	}
	else 
	{
		Out.Tex0 += (0.5f / cloth_size.xy);
	}
    return Out;
}

////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//Collision & Constraints
float4 global_movement;

float4 collision_sphere;
float4 collision_plane;

bool reset_cloth = false;

#define MAX_CLOTH_ELLIPSOID	16
int num_ellipsoid = 1;
float4x4 collision_ellipsoid_matrices[MAX_CLOTH_ELLIPSOID];
float4x4 collision_ellipsoid_inv_matrices[MAX_CLOTH_ELLIPSOID];

float3 distance_constraint(float3 position, float3 center, float targetDistance, float responsiveness)
{
    float3 delta = position - center;
	float delta_len = length(delta);
    float distance = delta_len; //max(delta_len, 1e-7);
	
    return (targetDistance - distance) * delta * (responsiveness / distance);
	
	//float delta_len_sq = dot(delta, delta);
    //float distancesq = max(delta_len_sq, 1e-7);
	//float targetDistanceSQ = targetDistance * targetDistance;
    //return (targetDistanceSQ - distancesq) * delta * (responsiveness / distance);
}
void floor_constraint(inout float3 x, float level)	//TODO: make this plane equation based
{
    if (x.z	< level) {
        x.z = level;
    }
}
void plane_constraint(inout float3 position, float3 normal, float dist)
{
    float distance = dot(position, normal) - dist;
	distance -= 0.05f;	//move a bit higher
    if (distance < 0) {
        position -= distance * normal;
    }
}
void sphere_constraint(inout float3 x, float3 center, float r)
{
    float3 delta = x - center;
    float dist = length(delta);
    if (dist < r) {
        x = center + delta*(r / dist);
    }
}
float3 ellipsoid_constraint(float3 position, float4x4 transform, float4x4 transformInv)
{
    float3 position0 = mul(transformInv, float4(position, 1));
    
    // Resolve constraint in this space
    float3 center = 0;
    float radius = 1.0f;
    float3 delta0 = position0 - center;
    float distance = length(delta0);
    if (distance < radius) {
		delta0.z = 0.0f;
		delta0 = (radius - distance) * (delta0 / distance);
		float3 delta = mul(transform, float4(delta0, 0));
        return delta;
    }
    else
        return 0;
}
/*TODOC0
texture collision_depth_maps[2];
float4x4 collision_depth_frame[2];

float3 depthmap_constraint(float depth_front, float depth_back, )
{
}*/

//TODOC0: seperate pass?
void do_collisions(inout float3 pos)
{
	//sphere_constraint(pos, collision_sphere.xyz, collision_sphere.w);
	for(int i_e = 0; i_e < num_ellipsoid; i_e++)
	{
		pos += ellipsoid_constraint(pos, collision_ellipsoid_matrices[i_e], collision_ellipsoid_inv_matrices[i_e]);
	}
	plane_constraint(pos, collision_plane.xyz, collision_plane.w);
	//floor_constraint(pos, 0.0f);	
}

float4 cloth_inner_dynamics_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	//float temp_timer_result = dot(abs(IN.Tex0-0.5f) * abs( time_var - ceil(time_var)), float2(0.5f, 0.5f));
	//return float4(IN.Tex0.x, IN.Tex0.y, temp_timer_result, 1.0f);
	
    /*const*/ float stiffness = 0.25f; //min(0.5,debug_vector.x * 0.48f);
	/*const*/ float static_stiffness = 0.75f; //min(1.0f, debug_vector.y * 0.95f);

    float2 uv = IN.Tex0;
	
	if(reset_cloth)
		return default_cloth_pos(uv);
	

	if( is_static(uv) )
	{
		return default_cloth_pos(uv);
	}
	else
	{
		// get current position
		float3 cur_pos = tex2D(PositionSampler, uv).rgb;
		float3 dx = float3(0.0f,0.0f,0.0f);
		
		float2 cloth_wh = float2(cloth_size.x*cloth_size.z, cloth_size.y*cloth_size.z);
		float constraintDist = cloth_size.z * CLOTH_SPACE_SCALE;
		
		float pixel_size = 1.0f / cloth_size.x;
		float inv_pixel_size = 1.0f - pixel_size;

		//linear springs
		if(true)
		{
			float2 neighbors_uv[] = { float2( pixel_size, 0.0),
									  float2(-pixel_size, 0.0),
									  float2( 0.0,  pixel_size), 
									  float2( 0.0, -pixel_size) };
			  
			// get positions of neighbouring particles
			if (uv.x < inv_pixel_size)
			{
				float3 x1 = tex2D(PositionSampler, uv + neighbors_uv[0]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[0]) ? static_stiffness : stiffness;
				dx = distance_constraint(cur_pos, x1, constraintDist, real_stiffness);
			}

			if (uv.x > pixel_size)
			{
				float3 x2 = tex2D(PositionSampler, uv + neighbors_uv[1]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[1]) ? static_stiffness : stiffness;
				dx = dx + distance_constraint(cur_pos, x2, constraintDist, real_stiffness);
			}

			if (uv.y < inv_pixel_size)
			{
				float3 x3 = tex2D(PositionSampler, uv + neighbors_uv[2]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[2]) ? static_stiffness : stiffness;
				dx = dx + distance_constraint(cur_pos, x3, constraintDist, real_stiffness);
			}

			if (uv.y > pixel_size)
			{
				float3 x4 = tex2D(PositionSampler, uv + neighbors_uv[3]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[3]) ? static_stiffness : stiffness;
				dx = dx + distance_constraint(cur_pos, x4, constraintDist, real_stiffness);
			}
		}
		
			
		//shear?
		if(true)
		{
			float2 neighbors_uv[] = { float2( pixel_size,  pixel_size),
									  float2(-pixel_size,  pixel_size),
									  float2( pixel_size, -pixel_size), 
									  float2(-pixel_size, -pixel_size) };
			                                       
			float3 dxs = float3(0.0f, 0.0f, 0.0f);
			
			float cross_constraintDist = constraintDist*sqrt(2.0f);	// -> sqrt(2*constraintDist*constraintDist);
			
			float shear_stiffness = 0.45f * 0.3f;//debug_vector.z;
			
			if ((uv.x < inv_pixel_size) && (uv.y < inv_pixel_size))
			{
				float3 xs1 = tex2D(PositionSampler, uv + neighbors_uv[0]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[0]) ? static_stiffness : stiffness;
				dxs = distance_constraint(cur_pos, xs1, cross_constraintDist, shear_stiffness * real_stiffness);
			}
			
			if ((uv.x > pixel_size) && (uv.y < inv_pixel_size))
			{
				float3 xs2 = tex2D(PositionSampler, uv + neighbors_uv[1]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[1]) ? static_stiffness : stiffness;
				dxs = dxs + distance_constraint(cur_pos, xs2, cross_constraintDist, shear_stiffness * real_stiffness);
			}

			if ((uv.x < inv_pixel_size) && (uv.y > pixel_size))
			{
				float3 xs3 = tex2D(PositionSampler, uv + neighbors_uv[2]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[2]) ? static_stiffness : stiffness;
				dxs = dxs + distance_constraint(cur_pos, xs3, cross_constraintDist, shear_stiffness * real_stiffness);
			}

			if ((uv.x > pixel_size) && (uv.y > pixel_size))
			{
				float3 xs4 = tex2D(PositionSampler, uv + neighbors_uv[3]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[3]) ? static_stiffness : stiffness;
				dxs = dxs + distance_constraint(cur_pos, xs4, cross_constraintDist, shear_stiffness * real_stiffness);
			}
				
			dx += dxs;
		}
		
		//bend?
		if(true)
		{
			float constraintDist2 = 2.0f * constraintDist;
			float2 neighbors_uv[] = { float2( pixel_size,  0.0f),
									  float2(-pixel_size,  0.0f),
									  float2( 0.0f,  pixel_size), 
									  float2( 0.0f, -pixel_size) };
									  
			float pixel_size2 = pixel_size * 2;
			float inv_pixel_size2 = 1.0f - pixel_size2;
			
			float3 dxb = float3(0.0f, 0.0f, 0.0f);
			
			if (uv.x < inv_pixel_size2)
			{
				float3 x1 = tex2D(PositionSampler, uv + neighbors_uv[0]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[0]) ? static_stiffness : stiffness;
				dxb = distance_constraint(cur_pos, x1, constraintDist2, 0.035 * real_stiffness);
			}

			if (uv.x > pixel_size2)
			{
				float3 x2 = tex2D(PositionSampler, uv + neighbors_uv[1]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[1]) ? static_stiffness : stiffness;
				dxb += distance_constraint(cur_pos, x2, constraintDist2, 0.035 * real_stiffness);
			}

			if (uv.y < inv_pixel_size2)
			{
				float3 x3 = tex2D(PositionSampler, uv + neighbors_uv[2]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[2]) ? static_stiffness : stiffness;
				dxb += distance_constraint(cur_pos, x3, constraintDist2, 0.035 * real_stiffness);
			}

			if (uv.y > pixel_size2)
			{
				float3 x4 = tex2D(PositionSampler, uv + neighbors_uv[3]).rgb;
				float real_stiffness = is_static(uv + neighbors_uv[3]) ? static_stiffness : stiffness;
				dxb += distance_constraint(cur_pos, x4, constraintDist2, 0.035 * real_stiffness);
			}
				
			dx += dxb;
		}
		
		float3 old_pos = cur_pos;
		
		cur_pos += dx;
		
		do_collisions(cur_pos);
		
		dx = cur_pos - old_pos;
		float len_diff = length(dx);
		if(len_diff > 0.15f * CLOTH_SPACE_SCALE)
		{
			cur_pos = old_pos + ((dx)/len_diff)*(0.15f*CLOTH_SPACE_SCALE);
		}
		
		return float4(cur_pos, 1.0f);
	}
}

technique cloth_inner_dynamics
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile ps_3_0 cloth_inner_dynamics_ps();
	}
}


float4 cloth_collisions_shader_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	if( is_static(IN.Tex0) )
	{
		return default_cloth_pos(IN.Tex0);
	}
	else
	{
		float3 cur_pos = tex2D(PositionSampler, IN.Tex0).rgb;
		//do_collisions(cur_pos);
		return float4(cur_pos,1.0f);
	}
}

technique cloth_collisions_shader
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile ps_3_0 cloth_collisions_shader_ps();
	}
}



////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

//verlet integration
float3 Integrate(float3 x, float3 oldx, float3 a, float timestep2, float damping)
{
    return damping*(x - oldx) + a*timestep2;
}

float4 cloth_forces_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	if( is_static(IN.Tex0) )	//use alpha channel for static/seam checks?
	{
		return default_cloth_pos(IN.Tex0); 
	}
	else
	{
		// get current and previous position
		float3 cur_pos = tex2D(PositionSampler, IN.Tex0).rgb;
		float3 old_pos = tex2D(PrevPositionSampler, IN.Tex0).rgb;
		
		const float damping = 0.98f;
		
		
		//TODOC0: air:
		//TODOC0: particle_mass / depends on iteration count
		float3 total_acc = float3(0,0,-9.8f);
		
		float3 world_normal_here = normalize(tex2D(NormalSampler, IN.Tex0).rgb * 2.0f - 1.0f);
		
		
		//apply wind:
		float wind_force = cloth_winddir_effect.w; 
		float3 winddir = cloth_winddir_effect.xyz;
		float wind_effect = dot(world_normal_here, float3(winddir));
		total_acc += winddir * wind_force * (wind_effect * wind_effect);
		
		//float air_effect_to_gravity = saturate(abs(world_normal_here.z));
		//total_acc.z *= 0.4; //0.3f - (0.15f * air_effect_to_gravity);
		
		//TODOC0: mass divide to particle count!
		
		
		// move the particle
		float3 delta_pos = Integrate(cur_pos*CLOTH_SPACE_SCALE_INV, old_pos*CLOTH_SPACE_SCALE_INV, total_acc, timestep*timestep, damping);
		cur_pos += delta_pos * CLOTH_SPACE_SCALE;
		
		
		//temp!	//TODOC0
		
		float len_diff = length(cur_pos-old_pos);
		if(len_diff > 0.05)
		{
			cur_pos = old_pos + ((cur_pos-old_pos)/len_diff)*0.05;
		}
	
		return float4(cur_pos, 1.0f);
	}
}

technique cloth_forces
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile PS_PROFILE cloth_forces_ps();
	}
}


////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
float4 cloth_init_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	return default_cloth_pos(IN.Tex0);
}
technique cloth_init
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile PS_PROFILE cloth_init_ps();
	}
}
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
float4 cloth_generate_normalmap_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	float3 pos_here = tex2D(PositionSampler, IN.Tex0).rgb;
	bool inverted = false;
	
	float3 pos_near, pos_up;
	if(IN.Tex0.x>(1.0f-cloth_size.z))
	{
		pos_near = tex2D(PositionSampler, IN.Tex0 - float2(cloth_size.z, 0.0f)).rgb;
		if (IN.Tex0.y>(1.0f-cloth_size.z))
		{
			pos_up   = tex2D(PositionSampler, IN.Tex0 - float2(0.0f, cloth_size.z)).rgb;
		}
		else
		{
			pos_up   = tex2D(PositionSampler, IN.Tex0 + float2(0.0f, cloth_size.z)).rgb;
			inverted = true;
		}
	}
	else if (IN.Tex0.y>(1.0f-cloth_size.z))
	{
		pos_near = tex2D(PositionSampler, IN.Tex0 + float2(cloth_size.z, 0.0f)).rgb;
		pos_up   = tex2D(PositionSampler, IN.Tex0 - float2(0.0f, cloth_size.z)).rgb;
		inverted = true;
	}
	else
	{
		pos_near = tex2D(PositionSampler, IN.Tex0 + float2(cloth_size.z, 0.0f)).rgb;
		pos_up   = tex2D(PositionSampler, IN.Tex0 + float2(0.0f, cloth_size.z)).rgb;
	}
		
	float3 dir1 = (pos_near - pos_here); 
	float3 dir2 = (pos_here - pos_up);
		
	float3 cross_result = cross(dir1, dir2);
	float3 normal_here = normalize( cross_result );
	if(inverted) 
		normal_here = -normal_here;
	
	normal_here = (normal_here*0.5f) + 0.5f;
	
	return float4(normal_here, 1.0f);
}
technique cloth_generate_normalmap
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile PS_PROFILE cloth_generate_normalmap_ps();	//TODOC0: ps30?
	}
}
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
float4 cloth_normalmap_blur_ps(VS_OUTPUT_CLOTH_SIM IN) : COLOR0
{
	float2 texCoord = IN.Tex0;
	float3 sample_start = tex2D(PositionSampler, texCoord).rgb;
	
	static const int SAMPLE_COUNT = 8;
	static const float2 offsets[SAMPLE_COUNT] = {
		-1, -1,
		  0, -1,
		  1, -1,
		 -1,  0,
		  1,  0,
		 -1,  1,
		  0,  1,
		  1,  1,
	};
	
	float sampleDist = cloth_size.z * 1.74f;
	float3 sample = sample_start;
	
	for (int i = 0; i < SAMPLE_COUNT; i++) {
	
		float2 sample_pos = texCoord + sampleDist * offsets[i];
		
		// !using_hdr -> non-lineer gamma!
		float3 sample_here;
		sample_here = tex2D(PositionSampler, sample_pos).rgb;
		sample += sample_here;
	}

	sample /= SAMPLE_COUNT;
	
	return float4(sample.rgb, 1);
}
technique cloth_normalmap_blur
{
	pass P0
	{
		VertexShader = compile VS_PROFILE cloth_simulation_vs(false);
		PixelShader = compile PS_PROFILE cloth_normalmap_blur_ps();
	}
}
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

struct VS_OUTPUT_COLLISION_DEPTHMAP
{
	float4 Pos          : POSITION;
	float  Depth		: TEXCOORD1;
};
VS_OUTPUT_COLLISION_DEPTHMAP vs_main_collision_depthmap (float4 vPosition : POSITION, float2 tc : TEXCOORD0, float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	VS_OUTPUT_COLLISION_DEPTHMAP Out;

	float4 vObjectPos = skinning_deform(vPosition, vBlendWeights, vBlendIndices);
	
	vObjectPos.z += debug_vector.z;
	
	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Depth = Out.Pos.z;

	return Out;
}

PS_OUTPUT cloth_depthmap_shader_ps(VS_OUTPUT_COLLISION_DEPTHMAP In)
{ 
	PS_OUTPUT Output;
	Output.RGBColor.rgb = In.Depth;
	Output.RGBColor.rgb = debug_vector.y + In.Depth;
	Output.RGBColor.a = 1.0f;
	return Output;
}

technique cloth_depthmap_shader
{
	pass P0
	{
		VertexShader = compile VS_PROFILE vs_main_collision_depthmap();
		PixelShader = compile PS_PROFILE cloth_depthmap_shader_ps();
	}
}
////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////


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
	
	half alpha_val = saturate(0.5f + ((dist_to_vertex - flora_detail_fade) / flora_detail_fade_inv ));
	 
	
	Out.Pos = mul(matWorldViewProj, vPosition);
	
	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	

	Out.Tex0 = tc;

	half4 diffuse_light = vAmbientColor;

	//directional lights, compute diffuse color
	diffuse_light += saturate(dot(vWorldN, -vSkyLightDir)) * vSkyLightColor;

	//point lights
	//diffuse_light += calculate_point_lights_diffuse(vWorldPos.xyz, vWorldN, false);
	
  half4 stuffcolor = vMaterialColor * vColor;
  
	//apply material color
	Out.Color = (stuffcolor * diffuse_light);
	Out.Color.a *= alpha_val;

	//shadow mapping variables
	half wNdotSun = saturate(dot(vWorldN, -vSunDir));
	Out.SunLight = (wNdotSun) * vSunColor * stuffcolor;
	if (PcfMode != PCF_NONE)
	{
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
		//Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}
	
	//apply fog
/* 	float3 P = mul(matWorldView, vPosition).xyz; //position in view space
	float d = length(P); */
  //float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(dist_to_vertex, vWorldPos.z);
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


	half3 vWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	half3 vWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	half3 vWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space

	//float3 P = mul(matWorldView, vPosition).xyz; //position in view space

	half3x3 TBNMatrix = half3x3(vWorld_tangent, vWorld_binormal, vWorldN); 

	if (PcfMode != PCF_NONE)
	{	
		half4 ShadowPos = mul(matSunViewProj, vWorldPos);
		Out.ShadowTexCoord = ShadowPos;
		Out.ShadowTexCoord.z /= ShadowPos.w;
//		Out.ShadowTexCoord.w = 1.0h;
		Out.ShadowTexelPos = Out.ShadowTexCoord.xy * fShadowMapSize;
		//shadow mapping variables end
	}

	Out.SunLightDir.xyz = mul(TBNMatrix, -vSunDir);  
	Out.SkyLightDir = mul(TBNMatrix, -vSkyLightDir);
	
/* 	#ifdef USE_LIGHTING_PASS
	Out.PointLightDir = vWorldPos;
	#else
	Out.PointLightDir.rgb = 2.0h * vPointLightDir.rgb - 1.0h;
	Out.PointLightDir.a = vPointLightDir.a;
	#endif */
	
	Out.VertexColor = vVertexColor;
	Out.VertexColor.a *= alpha_val;
	
	//STR: note that these are not in TBN space.. (used for fresnel only..)
	half3 vViewDir = normalize(vCameraPos.xyz - vWorldPos.xyz); //normalize(mul(TBNMatrix, (vCameraPos.xyz - vWorldPos.xyz) ));	// 
  float fresnel = 1-(saturate(dot(vViewDir, vWorldN)));
  fresnel*=fresnel+0.1h;
  
  Out.SunLightDir.w = fresnel;

	//Out.WorldNormal = vWorldN;

	//apply fog
	//float d = length(P);
  //float d = distance(vCameraPos.xyz, vWorldPos.xyz);
	Out.Fog = get_fog_amount_new(dist_to_vertex, vWorldPos.z);

	CLAMP_COLOR_OUTPUT(Out.VertexColor);
	return Out;
}

DEFINE_TECHNIQUES(tree_billboards_dot3_alpha, vs_main_bump_billboards, ps_main_bump_simple)


#endif
